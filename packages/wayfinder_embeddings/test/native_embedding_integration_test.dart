@Tags(['native'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:wayfinder_embeddings/okf_knowledge.dart';
import 'package:wayfinder_embeddings/src/util/similarity.dart';
import 'package:wayfinder_embeddings/wayfinder_embeddings.dart';

import '../tool/src/knowledge_case_evaluation.dart';

void main() {
  final model = defaultEmbeddingModelFile();
  test(
    'the handoff query ranks ownership above triage without context',
    () async {
      const fixture = 'fixtures/okf_retrieval';
      final data =
          jsonDecode(await File('$fixture/queries.json').readAsString())
              as Map<String, Object?>;
      final row = (data['queries']! as List)
          .cast<Map<String, Object?>>()
          .singleWhere((row) => row['id'] == 'handoff');
      final snapshot = await KnowledgeSnapshot.load(
        '$fixture/bundle',
        bundleId: 'handoff',
      );
      String body(String path) => snapshot.chunks
          .singleWhere((chunk) => chunk.sourcePath == path)
          .content;

      final embedder = await LlamaEmbedder.open(modelFile: model);
      addTearDown(embedder.dispose);
      final query = await embedder.generateQueryVector(row['query']! as String);
      final [ownership, triage] = await embedder.generateEmbeddings([
        body('guidance/ownership.md'),
        body('guidance/triage.md'),
      ]);
      expect(
        cosineSimilarity(query, ownership),
        greaterThan(cosineSimilarity(query, triage)),
      );
    },
    skip: Platform.environment['WAYFINDER_REQUIRE_NATIVE'] != '1',
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'strict oversized recovery embeds losslessly and retrieves saved lines',
    () async {
      final embedder = await LlamaEmbedder.open(
        modelFile: model,
        longInputPolicy: LongInputPolicy.reject,
      );
      addTearDown(embedder.dispose);
      final temp = await Directory.systemTemp.createTemp('strict-recovery-');
      addTearDown(() => temp.delete(recursive: true));
      final bundle = await Directory('${temp.path}/knowledge').create();
      final sources = {
        'recovery.md':
            '---\r\ntitle: Account recovery\r\ntype: reference\r\n---\r\n'
            'Reset your password using the recovery email link.\r\n\r\n'
            'Separator ${'-' * 700} end.\r\n\r\n'
            'Identifier ${'recovery_identifier_' * 100} end.\r\n\r\n'
            'Supplementary ${'😀' * 200} text.',
        'weather.md':
            '---\ntitle: Weather\ntype: reference\n---\nRain is forecast this weekend.',
        'context.md':
            '---\ntitle: ${'context ' * 600}\ntype: reference\n---\n'
            '# ${'heading ' * 600}\n\n'
            '  ${'-' * 700} end.\n\nKeep a backup of recovery codes.',
      };
      for (final entry in sources.entries) {
        await File('${bundle.path}/${entry.key}').writeAsString(entry.value);
      }
      final bytes = {
        for (final path in sources.keys)
          path: await File('${bundle.path}/$path').readAsBytes(),
      };
      final original = await KnowledgeSnapshot.load(
        bundle.path,
        bundleId: 'strict-recovery',
        maxChunkLength: 10000,
      );
      expect(
        await embedder.countTokens('Separator ${'-' * 700} end.'),
        greaterThan(embedder.model.maxTokens),
      );
      await expectLater(
        embedder.generateEmbedding('Separator ${'-' * 700} end.'),
        throwsArgumentError,
      );
      final fitted = await original.fitInputs(
        countTokens: embedder.countTokens,
        maxTokens: embedder.model.maxTokens,
        includeContext: true,
      );
      expect(fitted.sources, sources);
      expect(
        fitted.diagnostics.map((d) => d.code),
        containsAll(['oversized_segment_split', 'embedding_context_omitted']),
      );
      for (final parent in original.chunks) {
        final fragments = fitted.chunks.where(
          (c) =>
              c.id == parent.id ||
              (c.metadata['okf']! as Map)['parentChunkId'] == parent.id,
        );
        expect(fragments.map((c) => c.content).join(), parent.content);
      }
      for (final chunk in fitted.chunks) {
        expect(fitted.textFor(chunk, includeContext: true).trim(), isNotEmpty);
        expect(
          await embedder.countTokens(
            fitted.textFor(chunk, includeContext: true),
          ),
          lessThanOrEqualTo(embedder.model.maxTokens),
        );
      }
      final store = MemoryStore();
      addTearDown(store.close);
      final writer = KnowledgeIndex(
        store: store,
        embedder: embedder,
        includeContext: true,
        countTokens: embedder.countTokens,
        maxTokens: embedder.model.maxTokens,
      );
      expect(
        (await writer.synchronize(original)).embeddedChunks,
        fitted.chunks.length,
      );
      expect(embedder.truncatedInputs, 0);
      final saved = KnowledgeSnapshot.fromMap(
        Map<String, Object?>.from(
          jsonDecode(jsonEncode(fitted.toMap())) as Map,
        ),
      );
      expect(
        saved.diagnostics.map((d) => d.toJson()),
        fitted.diagnostics.map((d) => d.toJson()),
      );
      final reader = KnowledgeIndex.fromSnapshot(
        snapshot: saved,
        store: store,
        embedder: embedder,
        includeContext: true,
      );
      for (final (query, path, passage) in [
        ('How do I reset my password?', 'recovery.md', 'Reset your password'),
        ('Will it rain this weekend?', 'weather.md', 'Rain is forecast'),
      ]) {
        final hit = (await reader.search(query)).matches.first.chunk;
        expect(hit.sourcePath, path);
        expect(hit.content, contains(passage));
        expect(
          sources[path]!.replaceAll('\r\n', '\n').split('\n')[hit.lineStart -
              1],
          contains(passage),
        );
      }
      for (final path in sources.keys) {
        expect(await File('${bundle.path}/$path').readAsBytes(), bytes[path]);
      }
      expect(embedder.truncatedInputs, 0);
    },
    skip: Platform.environment['WAYFINDER_REQUIRE_NATIVE'] != '1',
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'strict body-only fitting preserves padding without blank inputs',
    () async {
      final embedder = await LlamaEmbedder.open(
        modelFile: model,
        longInputPolicy: LongInputPolicy.reject,
      );
      addTearDown(embedder.dispose);
      final original = KnowledgeSnapshot.fromSources({
        'guide.md':
            '---\ntitle: Guide\n---\n'
            '${' ' * 4000}${'hello ' * 600}',
      }, bundleId: 'body-only-whitespace');
      final fitted = await original.fitInputs(
        countTokens: embedder.countTokens,
        maxTokens: embedder.model.maxTokens,
        includeContext: false,
      );
      expect(fitted.chunks.length, greaterThan(1));
      expect(
        fitted.chunks.map((chunk) => chunk.content).join(),
        original.chunks.single.content,
      );
      final inputs = [
        for (final chunk in fitted.chunks)
          fitted.textFor(chunk, includeContext: false),
      ];
      for (final input in inputs) {
        expect(input.trim(), isNotEmpty);
      }
      expect(
        await embedder.generateEmbeddings(inputs),
        hasLength(inputs.length),
      );
      expect(embedder.truncatedInputs, 0);
    },
    skip: Platform.environment['WAYFINDER_REQUIRE_NATIVE'] != '1',
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'local model encodes queries, batches, and explicit long-input truncation',
    () async {
      final embedder = await LlamaEmbedder.open(
        modelFile: model,
        longInputPolicy: LongInputPolicy.truncate,
      );
      addTearDown(embedder.dispose);
      const relevant =
          'Reset your password using the recovery link sent to your email.';
      final documents = await embedder.generateEmbeddings([
        relevant,
        'Rain is forecast this weekend.',
      ]);
      final query = await embedder.generateQueryVector(
        'How can I regain access after forgetting my password?',
      );
      expect(query, hasLength(384));
      expect(
        cosineSimilarity(query, documents.first),
        greaterThan(cosineSimilarity(query, documents.last)),
      );
      expect(
        cosineSimilarity(
          await embedder.generateEmbedding(relevant),
          documents.first,
        ),
        closeTo(1, 1e-5),
      );
      expect(
        await embedder.generateEmbedding(List.filled(600, 'hello').join(' ')),
        hasLength(384),
      );
      expect(embedder.truncatedInputs, 1);

      // Real tokenizer budgets include heading context and special tokens.
      final longText = List.filled(600, 'hello').join(' ');
      final snapshot = KnowledgeSnapshot.fromSources(
        {
          'long.md':
              '---\ntitle: Long passage\ntype: reference\n---\n$longText',
        },
        bundleId: 'token-budget',
        maxChunkLength: 10000,
      );
      final fitted = await snapshot.fitInputs(
        countTokens: embedder.countTokens,
        maxTokens: embedder.model.maxTokens,
        includeContext: true,
      );
      expect(fitted.chunks.length, greaterThan(1));
      expect(fitted.chunks.map((chunk) => chunk.content).join(), longText);
      for (final chunk in fitted.chunks) {
        expect(
          await embedder.countTokens(
            fitted.textFor(chunk, includeContext: true),
          ),
          lessThanOrEqualTo(embedder.model.maxTokens),
        );
      }
      final tokenStore = MemoryStore();
      addTearDown(tokenStore.close);
      final index = KnowledgeIndex(
        store: tokenStore,
        embedder: embedder,
        includeContext: true,
        countTokens: embedder.countTokens,
        maxTokens: embedder.model.maxTokens,
      );
      final synchronized = await index.synchronize(snapshot);
      expect(synchronized.embeddedChunks, fitted.chunks.length);
      expect(
        embedder.truncatedInputs,
        1,
        reason: 'Fitted passages must not truncate',
      );
      expect((await index.synchronize(snapshot)).embeddedChunks, 0);

      final fixture = await KnowledgeCases.load();
      final store = MemoryStore();
      addTearDown(store.close);
      final rows = await fixture.evaluate(store, embedder: embedder);
      for (final row in rows.where(
        (row) => const [
          'exact_symbol',
          'authority_scoped',
          'freshness_scoped',
          'scope_server',
          'scope_browser',
          'historical_recovery',
          'missing_trust',
        ].contains(row['case']),
      )) {
        expect(
          row['top1Relevant'],
          isTrue,
          reason: '${row['case']}/${row['mode']}',
        );
      }
      // The encoder retrieves the fixture paraphrase, while the unscoped
      // deprecated hit still ranks first.
      expect(
        rows.singleWhere(
          (row) => row['case'] == 'paraphrase' && row['mode'] == 'dense',
        )['recall'],
        1.0,
      );
      expect(
        rows
            .where((row) => row['case'] == 'no_answer')
            .every((row) => (row['ids'] as List).isNotEmpty),
        isTrue,
      );
    },
    skip: Platform.environment['WAYFINDER_REQUIRE_NATIVE'] != '1',
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
