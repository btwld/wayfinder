import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mcp_dart/mcp_dart.dart';
import 'package:okf/okf_io.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/project.dart';
import 'package:wayfinder/wayfinder.dart';
import 'package:wayfinder_cli/src/cli.dart';
import 'package:wayfinder_cli/src/mcp_server.dart';
import 'package:wayfinder_cli/src/messages.dart';
import 'package:wayfinder_drift/wayfinder_drift.dart';
import 'package:wayfinder_embeddings/knowledge_store.dart';
import 'package:wayfinder_embeddings/testing.dart';

import 'support.dart';

void main() {
  Future<Directory> copyKnowledge(Directory temp) async {
    final bundle = await Directory(p.join(temp.path, 'knowledge')).create();
    for (final file in Directory(
      'test/fixtures/knowledge',
    ).listSync().whereType<File>()) {
      await file.copy(p.join(bundle.path, p.basename(file.path)));
    }
    return bundle;
  }

  WayfinderKnowledgeStore sqliteStore(Directory temp, {bool retain = false}) =>
      WayfinderKnowledgeStore(
        dataDirectory: Directory(p.join(temp.path, 'data')),
        encoder: DeterministicEncoderProvider(
          create: () => DeterministicTestEmbedder(vectorOf: keywordVector),
        ),
        retainEncoder: retain,
        formats: const [SqliteGenerationFormat()],
      );

  test('CLI publishes the SQLite marker that MCP reads', () async {
    final temp = await Directory.systemTemp.createTemp('wayfinder-cli-to-mcp-');
    addTearDown(() => temp.delete(recursive: true));
    final bundle = await copyKnowledge(temp);
    final output = <String>[];
    final errors = <String>[];
    final cliStore = sqliteStore(temp);
    addTearDown(cliStore.dispose);
    final cli = WayfinderCli(
      out: output.add,
      err: errors.add,
      knowledge: () => cliStore,
      notices: false,
    );
    expect(await cli.run(['index', bundle.path, '--output=json']), 0);
    final index = (jsonDecode(output.single) as Map)['index'] as String;
    final generation = File(p.join(index, 'current')).readAsStringSync();
    expect(
      File(
        p.join(index, generation, const SqliteGenerationFormat().marker),
      ).existsSync(),
      isTrue,
    );
    output.clear();
    expect(await cli.run(['status', bundle.path, '--output=json']), 0);
    expect(jsonDecode(output.single), {
      'bundle': bundle.path,
      'status': 'current',
      'warnings': <String>[],
    });

    final incoming = StreamController<List<int>>();
    addTearDown(() => incoming.close());
    final outgoing = StreamController<List<int>>();
    addTearDown(() => outgoing.close());
    final transport = IOStreamTransport(
      stream: incoming.stream,
      sink: outgoing.sink,
    );
    final serving = WayfinderMcpServer(
      rootPath: bundle.path,
      knowledge: sqliteStore(temp, retain: true),
    ).serve(transport: transport);
    final client = McpClient(
      const Implementation(name: 'wayfinder-test', version: '1.0.0'),
    );
    await client.connect(
      IOStreamTransport(stream: outgoing.stream, sink: incoming.sink),
    );
    try {
      final found = await client.callTool(
        const CallToolRequest(
          name: 'search',
          arguments: {'query': 'password', 'limit': 1},
        ),
      );
      expect(found.isError, isNot(true));
      expect(
        (found.content.single as TextContent).text,
        contains('recovery.md:'),
      );
    } finally {
      await client.close();
      await transport.close();
      await serving;
    }
    final database = File(
      p.join(index, generation, const SqliteGenerationFormat().marker),
    );
    final bytes = await database.readAsBytes();
    bytes[0] ^= 1;
    await database.writeAsBytes(bytes);
    output.clear();
    expect(await cli.run(['status', bundle.path, '--output=json']), 0);
    expect((jsonDecode(output.single) as Map)['status'], 'incompatible');
    expect(errors, isEmpty);
  });

  for (final project in [false, true]) {
    test(
      'a fresh ${project ? "project" : "bundle"} search can request status and coverage',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'wayfinder-mcp-coverage-',
        );
        addTearDown(() => temp.delete(recursive: true));
        final root = await copyKnowledge(temp);
        final bundle = ProjectBundle('knowledge', 'knowledge', root.path);
        final article = File(p.join(root.path, 'recovery.md'));
        await article.writeAsString(
          (await article.readAsString()).replaceFirst(
            'status: stable',
            'status: deprecated',
          ),
        );
        // Only the deprecated article matches the encoder's password keyword.
        await File(p.join(root.path, 'access.md')).writeAsString(
          '---\ntitle: Account access\ntype: reference\nstatus: stable\n---\n'
          '# Account access\n\nUse a backup code to sign in.\n',
        );
        await File(p.join(root.path, 'private.pdf')).writeAsString('omitted');
        await File(p.join(root.path, '.hidden')).writeAsString('ignored');
        final writer = sqliteStore(temp);
        try {
          final index = await writer.index(bundle);
          expect(index.unindexedFiles, ['private.pdf']);
        } finally {
          await writer.dispose();
        }
        final incoming = StreamController<List<int>>();
        final outgoing = StreamController<List<int>>();
        final transport = IOStreamTransport(
          stream: incoming.stream,
          sink: outgoing.sink,
        );
        final serving = WayfinderMcpServer(
          rootPath: project ? null : root.path,
          workingDirectory: temp,
          knowledge: sqliteStore(temp),
        ).serve(transport: transport);
        final client = McpClient(
          const Implementation(name: 'coverage-test', version: '1'),
        );
        await client.connect(
          IOStreamTransport(stream: outgoing.stream, sink: incoming.sink),
        );
        Future<String> search(Map<String, Object?> options) async {
          final result = await client.callTool(
            CallToolRequest(
              name: 'search',
              arguments: {'query': 'password', 'limit': 1, ...options},
            ),
          );
          expect(
            result.isError,
            isNot(true),
            reason: result.content.toString(),
          );
          return (result.content.single as TextContent).text;
        }

        try {
          final original = await search({});
          expect(original, contains('recovery.md:'));
          expect(original, contains('deprecated; match'));
          expect(original, isNot(contains('access.md:')));
          expect(original, isNot(contains('Excluded assets')));
          expect(
            await search({
              'statuses': ['deprecated'],
              'includeCoverage': false,
            }),
            original,
          );
          final report = await search({'includeCoverage': true});
          expect(report, startsWith(original));
          expect(report, contains('Excluded assets'));
          expect(report, contains('"knowledge" | 1 file'));
          expect(report, isNot(contains('private.pdf')));
          final filtered = await search({
            'statuses': ['stable'],
            'includeCoverage': true,
          });
          expect(filtered, isNot(contains('recovery.md')));
          final scope = project ? 'knowledge; ' : '';
          expect(
            filtered,
            contains('### knowledge/access.md:8-8 [${scope}stable; match]'),
            reason: 'Filter before applying the one-result limit',
          );
          expect(filtered, contains('1 file'));
          final empty = await search({
            'statuses': ['draft'],
            'includeCoverage': true,
          });
          expect(empty, contains('No passages found'));
          expect(empty, contains('1 file'));
        } finally {
          await client.close();
          await transport.close();
          await serving;
        }
      },
    );
  }

  test('search serves the published index with notices while another '
      'process indexes, and index reports busy', () async {
    final temp = await Directory.systemTemp.createTemp('wayfinder-mcp-read-');
    addTearDown(() => temp.delete(recursive: true));
    final bundle = await copyKnowledge(temp);
    final incoming = StreamController<List<int>>();
    addTearDown(() => incoming.close());
    final outgoing = StreamController<List<int>>();
    addTearDown(() => outgoing.close());
    final transport = IOStreamTransport(
      stream: incoming.stream,
      sink: outgoing.sink,
    );
    final serving = WayfinderMcpServer(
      rootPath: bundle.path,
      knowledge: WayfinderKnowledgeStore(
        dataDirectory: Directory(p.join(temp.path, 'data')),
        retainEncoder: true,
        encoder: DeterministicEncoderProvider(
          create: () => DeterministicTestEmbedder(vectorOf: keywordVector),
        ),
      ),
    ).serve(transport: transport);
    final client = McpClient(
      const Implementation(name: 'wayfinder-test', version: '1.0.0'),
    );
    await client.connect(
      IOStreamTransport(stream: outgoing.stream, sink: incoming.sink),
    );
    WayfinderFileLock? writer;
    try {
      final indexed = await client.callTool(
        const CallToolRequest(name: 'index'),
      );
      expect(indexed.isError, isNot(true));
      final index = _payload(indexed)['index']! as String;
      final recovery = File(p.join(bundle.path, 'recovery.md'));
      await recovery.writeAsString(
        '${await recovery.readAsString()}\nUse a backup code.\n',
      );
      writer = await WayfinderFileLock.tryExclusive(
        File(p.join(index, 'writer.lock')),
      );
      final found = await client.callTool(
        const CallToolRequest(name: 'search', arguments: {'query': 'password'}),
      );
      expect(found.isError, isNot(true));
      final text = (found.content.single as TextContent).text;
      expect(text, contains('recovery.md:'));
      expect(text, contains('match; source changed]'));
      expect(text, contains('Notice: refresh-in-progress: '));
      expect(text, contains('Notice: source-changed: recovery.md '));
      final busy = await client.callTool(const CallToolRequest(name: 'index'));
      expect(busy.isError, isTrue);
      expect((busy.content.single as TextContent).text, contains('busy'));
      await writer!.release();
      final stale = await client.callTool(
        const CallToolRequest(name: 'search', arguments: {'query': 'password'}),
      );
      expect(stale.isError, isTrue, reason: 'no refresh runs any more');
      expect(
        (stale.content.single as TextContent).text,
        contains('Index is stale'),
      );
    } finally {
      await writer?.release();
      await client.close();
      await transport.close();
      await serving;
    }
  });

  test('rejects missing and non-directory roots before serving', () async {
    final temp = await Directory.systemTemp.createTemp('wayfinder-mcp-root-');
    addTearDown(() => temp.delete(recursive: true));
    final file = await File('${temp.path}/file').writeAsString('fixture');
    for (final root in [file.path, '${temp.path}/missing']) {
      await expectLater(
        WayfinderMcpServer(rootPath: root, knowledge: _Knowledge()).serve(),
        throwsA(isA<FileSystemException>()),
      );
    }
  });

  test(
    'relative rootPath resolves against the injected working directory',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'wayfinder-mcp-relative-',
      );
      addTearDown(() => project.delete(recursive: true));
      await Directory(p.join(project.path, 'knowledge')).create();
      expect(
        Directory('knowledge').existsSync(),
        isFalse,
        reason: 'the process directory must not satisfy a relative root',
      );
      final incoming = StreamController<List<int>>();
      addTearDown(() => incoming.close());
      final outgoing = StreamController<List<int>>();
      addTearDown(() => outgoing.close());
      final transport = IOStreamTransport(
        stream: incoming.stream,
        sink: outgoing.sink,
      );
      final serving = WayfinderMcpServer(
        rootPath: 'knowledge',
        workingDirectory: project,
        knowledge: _Knowledge(),
      ).serve(transport: transport);
      final client = McpClient(
        const Implementation(name: 'relative-root', version: '1.0.0'),
      );
      await client.connect(
        IOStreamTransport(stream: outgoing.stream, sink: incoming.sink),
      );
      await client.close();
      await transport.close();
      await serving;
    },
  );
  test(
    'read-only MCP validate uses the same locked 2026.3 binding as CLI',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'wayfinder-mcp-profile-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final source = await Directory(p.join(temp.path, 'source')).create();
      final project = await Directory(p.join(temp.path, 'project')).create();
      final root = await Directory(p.join(project.path, 'knowledge')).create();
      final fixture = Directory(
        '../../packages/wayfinder/test/fixtures/configured-project/knowledge',
      );
      await for (final entity in fixture.list()) {
        if (entity is File) {
          await entity.copy(p.join(root.path, p.basename(entity.path)));
        }
      }
      await copyBitwildPackage(source.path);
      Future<void> git(List<String> arguments) async {
        final result = await Process.run(
          'git',
          arguments,
          workingDirectory: source.path,
        );
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      await git(['init', '-q']);
      await git(['config', 'user.email', 'test@example.test']);
      await git(['config', 'user.name', 'Wayfinder Test']);
      await git(['add', '.']);
      await git(['commit', '-q', '-m', 'Profile']);
      await git(['tag', 'v2026.3']);
      await File(p.join(project.path, 'wayfinder.json')).writeAsString(
        jsonEncode({
          'version': 1,
          'profiles': {
            'bitwild-profile': {
              'source': {
                'git': source.path,
                'ref': 'v2026.3',
                'path': 'profiles/bitwild',
              },
              'applies_to': ['knowledge'],
              'actors': {
                'process:fixture': {'name': 'Fixture process'},
              },
              'tags': [
                {'name': 'governance', 'description': 'Governance topic'},
              ],
            },
          },
        }),
      );
      final resolver = WayfinderProfileResolver(
        dataDirectory: Directory(p.join(temp.path, 'data')),
      );
      await resolver.resolve(project.path);
      final lock = File(p.join(project.path, 'wayfinder.lock'));
      final lockedBytes = await lock.readAsBytes();
      final incoming = StreamController<List<int>>();
      addTearDown(() => incoming.close());
      final outgoing = StreamController<List<int>>();
      addTearDown(() => outgoing.close());
      final transport = IOStreamTransport(
        stream: incoming.stream,
        sink: outgoing.sink,
      );
      final serving = WayfinderMcpServer(
        rootPath: root.path,
        knowledge: _Knowledge(),
        profileResolver: resolver,
      ).serve(transport: transport);
      final client = McpClient(
        const Implementation(name: 'configured-test', version: '1.0.0'),
        options: const McpClientOptions(protocol: McpProtocol.legacy),
      );
      try {
        await client.connect(
          IOStreamTransport(stream: outgoing.stream, sink: incoming.sink),
        );
        final result = await client.callTool(
          const CallToolRequest(name: 'validate'),
        );
        final expected = await validateWithProfileSources(
          root.path,
          resolver: resolver,
        );
        expect(expected.profileRelease, '2026.3');
        expect(expected.profileState, ProfileState.pass);
        expect(_payload(result), {
          ...expected.toJson(),
          'exit_code': expected.exitCode,
        });
        final cliOutput = <String>[];
        final cli = WayfinderCli(
          out: cliOutput.add,
          err: (_) {},
          notices: false,
          profileResolver: () => resolver,
        );
        expect(await cli.run(['validate', root.path, '--output=json']), 0);
        final cliResult = jsonDecode(cliOutput.single) as Map<String, dynamic>;
        expect(_payload(result), {...cliResult, 'exit_code': 0});

        final configFile = File(p.join(project.path, 'wayfinder.json'));
        final config =
            jsonDecode(await configFile.readAsString()) as Map<String, dynamic>;
        ((((config['profiles'] as Map)['bitwild-profile'] as Map)['tags'])
                as List)
            .add({'name': 'new-topic', 'description': 'A new project topic'});
        await configFile.writeAsString(jsonEncode(config));
        cliOutput.clear();
        expect(await cli.run(['validate', root.path, '--output=json']), 2);
        final staleCli = jsonDecode(cliOutput.single) as Map<String, dynamic>;
        expect((staleCli['okf'] as Map)['state'], 'PASS');
        expect((staleCli['profile'] as Map)['state'], 'NOT ASSESSED');
        expect((staleCli['diagnostics'] as List).single, {
          'id': 'wayfinder/profile-unresolved',
          'level': 'error',
          'message':
              'Profile lock is stale: the configuration changed after '
              'wayfinder get. Run wayfinder get.',
          'location': {'path': 'wayfinder.json'},
        });
        final staleMcp = await client.callTool(
          const CallToolRequest(name: 'validate'),
        );
        expect(_payload(staleMcp), {...staleCli, 'exit_code': 2});
        expect(await lock.readAsBytes(), lockedBytes);
      } finally {
        await client.close();
        await transport.close();
        await serving;
      }
    },
  );
  for (final protocol in [McpProtocol.legacy, McpProtocol.require2026]) {
    group('$protocol', () {
      late McpClient client;
      late _ProgressTransport serverTransport;
      late Future<void> serving;
      late _Knowledge knowledge;
      late String root;
      setUp(() async {
        root = await Directory(
          'test/fixtures/knowledge',
        ).resolveSymbolicLinks();
        knowledge = _Knowledge();
        final incoming = StreamController<List<int>>();
        addTearDown(() => incoming.close());
        final outgoing = StreamController<List<int>>();
        addTearDown(() => outgoing.close());
        serverTransport = _ProgressTransport(
          stream: incoming.stream,
          sink: outgoing.sink,
        );
        serving = WayfinderMcpServer(
          rootPath: root,
          knowledge: knowledge,
        ).serve(transport: serverTransport);
        client = McpClient(
          const Implementation(name: 'wayfinder-test', version: '1.0.0'),
          options: McpClientOptions(protocol: protocol),
        );
        await client.connect(
          IOStreamTransport(stream: outgoing.stream, sink: incoming.sink),
        );
      });
      tearDown(() async {
        knowledge.finishIndex?.complete();
        await client.close();
        await serverTransport.close();
        await serving;
        expect(knowledge.disposed, isTrue);
      });

      test('index only accepts a progress token in request metadata', () async {
        final tool = (await client.listTools()).tools.singleWhere(
          (t) => t.name == 'index',
        );
        final schema = tool.inputSchema.toJson();
        expect(schema, {'type': 'object', 'additionalProperties': false});
        final invalid = await client.callTool(
          const CallToolRequest(name: 'index', arguments: {'progressToken': 1}),
        );
        expect(invalid.isError, isTrue);
        for (final token in <Object?>[null, true, 0.5, [], {}]) {
          expect(
            () => JsonRpcMessage.fromJson({
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'tools/call',
              'params': {
                'name': 'index',
                '_meta': {'progressToken': token},
              },
            }),
            throwsFormatException,
          );
        }
        expect(knowledge.calls, isEmpty);
        final plain = await client.callTool(
          const CallToolRequest(name: 'index'),
        );
        // The SDK also accepts an integral double. Only Dart int and
        // String tokens enable Wayfinder's observer.
        expect((await _index(client, 2.0)).toJson(), plain.toJson());
        expect(serverTransport.events, isEmpty);
        final events = <Progress>[];
        final observed = await client.callTool(
          const CallToolRequest(name: 'index'),
          options: RequestOptions(onprogress: events.add),
        );
        expect(observed.toJson(), plain.toJson());
        expect(events.first.message, 'Bundle 1 started');
        expect(
          events.last.message,
          'Bundle 1 succeeded current=false embedded=3 written=3 removed=0',
        );
      });

      test('active tokens are distinct, exclusive and reusable', () async {
        final release = knowledge.finishIndex = Completer<void>();
        final first = _index(client, 7);
        await knowledge.indexStarted.future;
        knowledge.finishIndex = null;
        try {
          // Neither duplicate may release the owner's reservation.
          for (var i = 0; i < 2; i++) {
            expect((await _index(client, 7)).isError, isFalse);
          }
          expect((await _index(client, '7')).isError, isFalse);
          expect(serverTransport.messages(7), ['Bundle 1 started']);
          expect(
            serverTransport.messages('7').last,
            startsWith('Bundle 1 succeeded'),
          );
        } finally {
          release.complete();
        }
        expect((await first).isError, isFalse);
        expect(
          serverTransport.messages(7).last,
          startsWith('Bundle 1 succeeded'),
        );
        serverTransport.events.clear();
        await _index(client, 7);
        expect(serverTransport.messages(7).first, 'Bundle 1 started');
      });

      test('coalesces a burst while a notification is in flight', () async {
        final sent = Completer<void>();
        final burst = Completer<void>();
        final resume = Completer<void>();
        serverTransport.beforeProgress = () => sent.future;
        knowledge.onIndex = (bundle, notify) async {
          for (var i = 0; i <= 100; i++) {
            notify!(
              IndexProgress(IndexPhase.embedding, completed: i, total: 100),
            );
          }
          burst.complete();
          await resume.future;
        };
        final call = _index(client, 'burst');
        await burst.future;
        await Future<void>.delayed(Duration.zero);
        expect(serverTransport.events, hasLength(1));
        sent.complete();
        await Future<void>.delayed(Duration.zero);
        resume.complete();
        expect((await call).isError, isFalse);
        expect(serverTransport.messages('burst'), [
          'Bundle 1 started',
          'Bundle 1 embedding 100/100',
          startsWith('Bundle 1 succeeded'),
        ]);
      });

      test(
        'a stalled or broken observer cannot fail or hang indexing',
        () async {
          final stalled = Completer<void>();
          serverTransport.beforeProgress = () => stalled.future;
          final result = await _index(
            client,
            'slow',
          ).timeout(const Duration(seconds: 5));
          expect(_payload(result)['embeddedChunks'], 3);
          stalled.completeError(StateError('late failure'));
          serverTransport.beforeProgress = () async =>
              throw StateError('broken');
          final broken = await _index(client, 'broken');
          expect(broken.toJson(), result.toJson());
          expect(serverTransport.messages('slow'), ['Bundle 1 started']);
          expect(serverTransport.messages('broken'), ['Bundle 1 started']);
        },
      );

      test(
        'aborting a blocked observer drops pending updates and keeps indexing',
        () async {
          final blocked = Completer<void>();
          final entered = Completer<void>();
          final release = knowledge.finishIndex = Completer<void>();
          serverTransport.beforeProgress = () {
            if (!entered.isCompleted) entered.complete();
            return blocked.future;
          };
          knowledge.onIndex = (bundle, notify) async {
            notify!(const IndexProgress(IndexPhase.loading));
          };
          final abort = BasicAbortController();
          final call = client.callTool(
            const CallToolRequest(name: 'index'),
            options: RequestOptions(onprogress: (_) {}, signal: abort.signal),
          );
          final cancelled = expectLater(call, throwsA(anything));
          await entered.future;
          abort.abort('stop observing');
          await cancelled;
          // Ensure the cancellation has reached the server.
          await client.listTools();
          blocked.complete();
          release.complete();
          knowledge.finishIndex = null;
          await Future<void>.delayed(Duration.zero);
          expect(knowledge.indexFinished, isTrue);
          expect(serverTransport.events, hasLength(1));
        },
      );

      test('only the store outcome completes a bundle', () async {
        knowledge.current = true;
        knowledge.onIndex = (bundle, notify) async {
          notify!(const IndexProgress(IndexPhase.scanning));
          await Future<void>.delayed(Duration.zero);
        };
        expect(_payload(await _index(client, 'current'))['current'], true);
        expect(serverTransport.messages('current'), [
          'Bundle 1 started',
          'Bundle 1 scanning',
          'Bundle 1 succeeded current=true embedded=0 written=0 removed=0',
        ]);
        for (final code in ['cancelled', 'private-code']) {
          knowledge.onIndex = (bundle, notify) async {
            notify!(const IndexProgress(IndexPhase.publishing));
            await Future<void>.delayed(Duration.zero);
            throw WayfinderException(code, 'private path');
          };
          final failure = await _index(client, code);
          expect(failure.isError, isTrue);
          expect((failure.content.single as TextContent).text, 'private path');
          expect(serverTransport.messages(code), [
            'Bundle 1 started',
            'Bundle 1 publishing',
            code == 'cancelled' ? 'Bundle 1 cancelled' : 'Bundle 1 failed',
          ]);
        }
      });

      test('MCP rejects every supplied retired mode', () async {
        for (final mode in ['dense', 'bm25', 'hybrid']) {
          final result = await client.callTool(
            CallToolRequest(
              name: 'search',
              arguments: {'query': 'password', 'mode': mode},
            ),
          );
          expect(result.isError, isTrue);
        }
        expect(knowledge.calls, isEmpty);
        final result = await client.callTool(
          const CallToolRequest(
            name: 'search',
            arguments: {'query': 'password'},
          ),
        );
        expect(result.isError, isNot(true));
      });

      test('discovery is lazy and tools describe their effects', () async {
        final tools = (await client.listTools()).tools;
        expect(
          tools.map((tool) => tool.name),
          unorderedEquals(['validate', 'index', 'search', 'graph', 'query']),
        );
        expect(
          tools.singleWhere((t) => t.name == 'index').annotations?.readOnlyHint,
          false,
        );
        expect(
          tools
              .singleWhere((t) => t.name == 'search')
              .annotations
              ?.readOnlyHint,
          true,
        );
        expect(
          tools.singleWhere((t) => t.name == 'graph').annotations?.readOnlyHint,
          true,
        );
        final schema = tools
            .singleWhere((t) => t.name == 'search')
            .inputSchema
            .toJson();
        expect(schema['type'], 'object');
        expect(schema['additionalProperties'], false);
        expect(schema['required'], ['query']);
        final properties = schema['properties'] as Map;
        expect(properties['query'], containsPair('pattern', r'[^\s\u0085]'));
        expect(
          properties['limit'],
          allOf(
            containsPair('type', 'integer'),
            containsPair('minimum', 1),
            containsPair('maximum', 100),
            containsPair('default', 5),
          ),
        );
        expect(knowledge.calls, isEmpty);
        final graphSchema = tools
            .singleWhere((t) => t.name == 'graph')
            .inputSchema
            .toJson();
        expect(graphSchema['type'], 'object');
        expect(graphSchema['additionalProperties'], false);
        expect(graphSchema['required'], isNull);
        final graphProperties = graphSchema['properties'] as Map;
        expect(
          graphProperties['types'],
          allOf(
            containsPair('type', 'array'),
            containsPair('uniqueItems', true),
          ),
        );
        expect(
          graphProperties['resolutions'],
          containsPair(
            'items',
            containsPair('enum', wayfinderGraphResolutions()),
          ),
        );
      });

      test('validation preserves findings, diagnostics and the gate without '
          'inference', () async {
        final expected = await validateWithProfileSources(
          root,
          resolver: _defaultResolver(),
        );
        final result = await client.callTool(
          const CallToolRequest(name: 'validate'),
        );
        expect(result.isError, isNot(true));
        expect(_payload(result), {
          ...expected.toJson(),
          'exit_code': expected.exitCode,
        });
        expect(_payload(result), contains('diagnostics'));
        expect(_payload(result)['gate'], {'state': expected.gate.wireValue});
        expect(knowledge.calls, isEmpty);
      });

      test('graph projects the ordinary OKF JSON without retrieval', () async {
        final loaded = await const OkfBundleLoader().inspect(root);
        expect(loaded.hasFindings, isFalse);
        final expected = OkfGraph.fromBundle(loaded.bundle);
        final result = await client.callTool(
          const CallToolRequest(name: 'graph'),
        );
        expect(result.isError, isNot(true));
        expect(_payload(result), {
          ...expected.toJson(),
          'field_edges': <Object?>[],
        });
        final filtered = await client.callTool(
          const CallToolRequest(
            name: 'graph',
            arguments: {
              'types': ['reference'],
            },
          ),
        );
        expect(_payload(filtered), {
          ...OkfGraph.fromBundle(
            loaded.bundle,
            query: OkfGraphQuery(conceptTypes: ['reference']),
          ).toJson(),
          'field_edges': <Object?>[],
        });
        expect(knowledge.calls, isEmpty);
      });

      test(
        'index and search use the bound service and search defaults',
        () async {
          final index = await client.callTool(
            const CallToolRequest(name: 'index'),
          );
          expect(_payload(index)['embeddedChunks'], 3);
          final result = await client.callTool(
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'forgotten password'},
            ),
          );
          expect(result.isError, isNot(true));
          expect(
            (result.content.single as TextContent).text,
            'Notice: fixture notice\nNo passages found.',
          );
          await client.callTool(
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'password', 'limit': 2.0},
            ),
          );
          expect(knowledge.calls, [
            'index:$root',
            'search:$root:forgotten password:5',
            'search:$root:password:2',
          ]);
        },
      );

      test(
        'closed schemas reject bad arguments before service calls',
        () async {
          for (final request in [
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'caching', 'reranker': 'bge-v2-m3-metal'},
            ),
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'caching', 'reranker': 'qwen3-0.6b-metal'},
            ),
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'caching', 'researchContext': 'dense'},
            ),
            const CallToolRequest(
              name: 'search',
              arguments: {
                'query': 'caching',
                'researchContext': 'dense-sections',
              },
            ),
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'caching', 'researchTrace': true},
            ),
            const CallToolRequest(
              name: 'index',
              arguments: {'bundle': '/another/root'},
            ),
            const CallToolRequest(
              name: 'validate',
              arguments: {'strict': true},
            ),
            for (final bad in <Object?>[
              'stable',
              [],
              [' '],
              ['stable', 'stable'],
              [1],
            ])
              CallToolRequest(
                name: 'search',
                arguments: {'query': 'x', 'statuses': bad},
              ),
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'x', 'includeCoverage': 'yes'},
            ),
            const CallToolRequest(name: 'search', arguments: {}),
            const CallToolRequest(name: 'search', arguments: {'query': '  '}),
            const CallToolRequest(name: 'search', arguments: {'query': ''}),
            const CallToolRequest(
              name: 'search',
              arguments: {'query': '\u0085'},
            ),
            const CallToolRequest(name: 'search', arguments: {'query': null}),
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'x', 'limit': null},
            ),
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'x', 'limit': 0},
            ),
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'x', 'limit': 101},
            ),
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'x', 'limit': 1.5},
            ),
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'x', 'mode': 'unknown'},
            ),
            const CallToolRequest(name: 'graph', arguments: {'mode': 'dense'}),
            const CallToolRequest(name: 'graph', arguments: {'types': null}),
            const CallToolRequest(
              name: 'graph',
              arguments: {
                'resolutions': ['nope'],
              },
            ),
          ]) {
            expect(
              (await client.callTool(request)).isError,
              true,
              reason: request.toJson().toString(),
            );
          }
          expect(knowledge.calls, isEmpty);
        },
      );

      test('index warnings match CLI JSON in one text block', () async {
        knowledge.warnings = const [
          KnowledgeInputDiagnostic(
            code: 'embedding_context_omitted',
            sourcePath: 'guide.md',
            lineStart: 5,
            lineEnd: 12,
            affectedChunks: 1,
          ),
        ];
        final result = await client.callTool(
          const CallToolRequest(name: 'index'),
        );
        expect(result.isError, isNot(true));
        expect(result.content, hasLength(1));
        final output = <String>[];
        final errors = <String>[];
        final cli = WayfinderCli(
          out: output.add,
          err: errors.add,
          knowledge: () => knowledge,
        );
        expect(await cli.run(['index', root, '--output=json']), 0);
        expect(_payload(result), jsonDecode(output.single));
        expect(
          _payload(result)['warnings'],
          knowledge.warnings.map((d) => d.toJson()).toList(),
        );
        expect(errors, isEmpty);
      });

      test('a search the client cancels is cancelled in the store, and the '
          'session goes on', () async {
        final entered = Completer<WayfinderCancellation?>();
        final stopped = Completer<void>();
        knowledge.onSearch = (cancel) async {
          entered.complete(cancel);
          await cancel!.whenCancelled;
          stopped.complete();
          throw const WayfinderException.cancelled();
        };
        final abort = BasicAbortController();
        final call = client.callTool(
          const CallToolRequest(
            name: 'search',
            arguments: {'query': 'password'},
          ),
          options: RequestOptions(signal: abort.signal),
        );
        final observed = call.then<void>(
          (_) => fail('A cancelled call has no result.'),
          onError: (Object _) {},
        );
        expect((await entered.future)!.isCancelled, isFalse);
        abort.abort('No longer needed.');
        await stopped.future.timeout(const Duration(seconds: 5));
        await observed;
        knowledge.onSearch = null;
        final next = await client.callTool(
          const CallToolRequest(
            name: 'search',
            arguments: {'query': 'password'},
          ),
        );
        expect(next.isError, isNot(true));
      });

      test('disconnect cancels an active search', () async {
        final entered = Completer<void>();
        final stopped = Completer<void>();
        knowledge.onSearch = (cancel) async {
          entered.complete();
          await cancel!.whenCancelled;
          stopped.complete();
          throw const WayfinderException.cancelled();
        };
        final call = client.callTool(
          const CallToolRequest(
            name: 'search',
            arguments: {'query': 'password'},
          ),
        );
        final observed = call.then<void>((_) {}, onError: (Object _) {});
        await entered.future;
        await client.close();
        await serverTransport.close();
        await stopped.future.timeout(const Duration(seconds: 5));
        await serving;
        await observed;
      });

      test('a stale-index error does not end the session', () async {
        knowledge.failSearch = true;
        final error = await client.callTool(
          const CallToolRequest(
            name: 'search',
            arguments: {'query': 'password'},
          ),
        );
        expect(error.isError, true);
        expect(
          (error.content.single as TextContent).text,
          contains('wayfinder index'),
        );
        knowledge.failSearch = false;
        final recovered = await client.callTool(
          const CallToolRequest(
            name: 'search',
            arguments: {'query': 'password'},
          ),
        );
        expect(recovered.isError, isNot(true));
      });

      test(
        'disconnect drains an active operation before completing serve',
        () async {
          knowledge.finishIndex = Completer<void>();
          final call = _index(client, 'disconnect');
          // Disconnect can reject the pending client request; observe it before closing.
          final observed = call.then<void>((_) {}, onError: (Object _) {});
          await knowledge.indexStarted.future;
          var stopped = false;
          final completion = serving.then((_) => stopped = true);
          await client.close();
          await serverTransport.close();
          await Future<void>.delayed(Duration.zero);
          expect(stopped, false);
          knowledge.finishIndex!.complete();
          knowledge.finishIndex = null;
          await completion;
          await observed;
          expect(knowledge.indexFinished, true);
          expect(serverTransport.messages('disconnect'), ['Bundle 1 started']);
        },
      );
    });

    group('$protocol project bundles', () {
      late Directory project;
      late _Knowledge knowledge;
      late McpClient client;
      late _ProgressTransport serverTransport;
      late Future<void> serving;
      const paths = ['.wayfinder/bundles/shared-kit', 'knowledge'];
      Future<void> configure(List<String> bundles) =>
          File(p.join(project.path, 'wayfinder.json')).writeAsString(
            jsonEncode({
              'version': 1,
              'profiles': {
                'test-profile': {
                  'source': {
                    'git': 'https://example.test/profile',
                    'ref': 'main',
                    'path': 'profile',
                  },
                  'applies_to': bundles,
                },
              },
            }),
          );
      setUp(() async {
        project = await Directory.systemTemp.createTemp(
          'wayfinder-mcp-project-',
        );
        await Directory(p.join(project.path, '.git')).create();
        for (final path in [...paths, 'unconfigured']) {
          final bundle = await Directory(
            p.join(project.path, path),
          ).create(recursive: true);
          await for (final file in Directory(
            'test/fixtures/knowledge',
          ).list()) {
            if (file is File) {
              await file.copy(p.join(bundle.path, p.basename(file.path)));
            }
          }
        }
        await configure(paths);
        knowledge = _Knowledge();
        final incoming = StreamController<List<int>>();
        addTearDown(() => incoming.close());
        final outgoing = StreamController<List<int>>();
        addTearDown(() => outgoing.close());
        serverTransport = _ProgressTransport(
          stream: incoming.stream,
          sink: outgoing.sink,
        );
        serving = WayfinderMcpServer(
          workingDirectory: project,
          knowledge: knowledge,
        ).serve(transport: serverTransport);
        client = McpClient(
          const Implementation(name: 'project-test', version: '1.0.0'),
          options: McpClientOptions(protocol: protocol),
        );
        await client.connect(
          IOStreamTransport(stream: outgoing.stream, sink: incoming.sink),
        );
      });
      tearDown(() async {
        await client.close();
        await serverTransport.close();
        await serving;
        await project.delete(recursive: true);
      });

      test(
        'reports unknown coverage separately for each project bundle',
        () async {
          final result = await client.callTool(
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'caching', 'includeCoverage': true},
            ),
          );
          expect(result.isError, isNot(true));
          final text = (result.content.single as TextContent).text;
          for (final path in paths) {
            expect(text, contains('"$path" | unknown'));
          }
          expect(knowledge.calls, hasLength(1));
        },
      );

      test(
        'search defaults to all configured bundles with CLI-equivalent ranking and citations',
        () async {
          await client.listTools();
          expect(knowledge.calls, isEmpty);
          final result = await client.callTool(
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'caching', 'limit': 2},
            ),
          );
          expect(result.isError, isNot(true));
          final text = (result.content.single as TextContent).text;
          expect(text, contains('## Matches'));
          expect(
            text,
            contains('### knowledge/guide.md:1-2 [knowledge; stable; match]'),
          );
          expect(
            text,
            contains(
              '### ${paths.first}/guide.md:1-2 [shared-kit; stable; match]',
            ),
          );
          expect(knowledge.calls, hasLength(1));
          expect(knowledge.calls.single, startsWith('searchBundles:'));
          expect(knowledge.calls.single, isNot(contains('unconfigured')));
          final output = <String>[];
          final cli = WayfinderCli(
            out: output.add,
            knowledge: () => knowledge,
            workingDirectory: project,
            notices: false,
          );
          expect(await cli.run(['search', 'caching', '--limit=2']), 0);
          expect(text, output.single);
          final limited =
              ((await client.callTool(
                        const CallToolRequest(
                          name: 'search',
                          arguments: {'query': 'caching', 'limit': 1},
                        ),
                      )).content.single
                      as TextContent)
                  .text;
          expect(
            limited,
            contains('### knowledge/guide.md:1-2 [knowledge; stable; match]'),
          );
          expect(limited, isNot(contains('shared-kit')));
        },
      );

      test(
        'index refreshes every configured bundle with CLI-equivalent JSON',
        () async {
          final result = await client.callTool(
            const CallToolRequest(name: 'index'),
          );
          expect(result.isError, isNot(true));
          final bundles = _payload(result)['bundles'] as List;
          expect(bundles.map((bundle) => (bundle as Map)['path']), paths);
          expect(knowledge.calls.map((call) => p.basename(call)), [
            'shared-kit',
            'knowledge',
          ]);
          final output = <String>[];
          final cli = WayfinderCli(
            out: output.add,
            knowledge: () => knowledge,
            workingDirectory: project,
            notices: false,
          );
          expect(await cli.run(['index', '--output=json']), 0);
          expect(_payload(result), jsonDecode(output.single));
          expect(
            await File(p.join(project.path, 'wayfinder.lock')).exists(),
            isFalse,
          );
        },
      );

      test('progress spans bundles and stops at the first failure', () async {
        await configure([...paths, 'unconfigured']);
        knowledge.onIndex = (bundle, notify) async {
          if (bundle.path == paths.last) {
            throw const WayfinderException('index-busy', 'busy');
          }
        };
        final result = await _index(client, 'project');
        expect(result.isError, isTrue);
        expect(
          (result.content.single as TextContent).text,
          '${paths.last}: busy',
        );
        expect(knowledge.calls, hasLength(2));
        expect(serverTransport.messages('project'), [
          'Bundle 1 started',
          'Bundle 1 succeeded current=false embedded=3 written=3 removed=0',
          'Bundle 2 started',
          'Bundle 2 failed index-busy',
        ]);
        expect(serverTransport.events, hasLength(4));
      });

      test(
        'a timed-out send cannot restart progress on later bundles',
        () async {
          final blocked = Completer<void>();
          serverTransport.beforeProgress = () => blocked.future;
          final result = await _index(
            client,
            'slow',
          ).timeout(const Duration(seconds: 5));
          expect(_payload(result)['bundles'], hasLength(2));
          blocked.complete();
          await Future<void>.delayed(Duration.zero);
          expect(serverTransport.messages('slow'), ['Bundle 1 started']);
        },
      );

      test('validation and graph keep independent bundle reports', () async {
        final validation = _payload(
          await client.callTool(const CallToolRequest(name: 'validate')),
        );
        final graph = _payload(
          await client.callTool(const CallToolRequest(name: 'graph')),
        );
        for (var i = 0; i < paths.length; i++) {
          final root = await Directory(
            p.join(project.path, paths[i]),
          ).resolveSymbolicLinks();
          final expected = await validateWithProfileSources(
            root,
            resolver: _defaultResolver(),
          );
          expect((validation['bundles'] as List)[i], {
            'name': p.basename(paths[i]),
            'path': paths[i],
            ...commandValidation(expected).toJson(),
            'exit_code': expected.exitCode,
          });
          expect((graph['bundles'] as List)[i], {
            'name': p.basename(paths[i]),
            'path': paths[i],
            ...(await projectWayfinderGraph(root)).toJson(),
          });
        }
        expect(knowledge.calls, isEmpty);
        expect(
          await File(p.join(project.path, 'wayfinder.lock')).exists(),
          isFalse,
        );
      });

      test('a server started in a subdirectory finds the project', () async {
        final child = await Directory(
          p.join(project.path, 'lib', 'ui'),
        ).create(recursive: true);
        final incoming = StreamController<List<int>>();
        addTearDown(() => incoming.close());
        final outgoing = StreamController<List<int>>();
        addTearDown(() => outgoing.close());
        final transport = IOStreamTransport(
          stream: incoming.stream,
          sink: outgoing.sink,
        );
        final nested = WayfinderMcpServer(
          workingDirectory: child,
          knowledge: knowledge,
        ).serve(transport: transport);
        final nestedClient = McpClient(
          const Implementation(name: 'nested-test', version: '1.0.0'),
          options: McpClientOptions(protocol: protocol),
        );
        try {
          await nestedClient.connect(
            IOStreamTransport(stream: outgoing.stream, sink: incoming.sink),
          );
          final search = await nestedClient.callTool(
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'caching'},
            ),
          );
          expect(search.isError, isNot(true));
          expect(knowledge.calls.single, contains('shared-kit'));
          expect(knowledge.calls.single, contains('knowledge'));
          final graph = _payload(
            await nestedClient.callTool(const CallToolRequest(name: 'graph')),
          );
          expect([
            for (final bundle in graph['bundles']! as List<Object?>)
              (bundle! as Map<String, Object?>)['path'],
          ], paths);
        } finally {
          await nestedClient.close();
          await transport.close();
          await nested;
        }
      });

      test(
        'graph load failures identify the bundle and leave the session usable',
        () async {
          final broken = File(p.join(project.path, paths.first, 'broken.md'));
          await broken.writeAsBytes(const [0xff, 0xfe]);
          final result = await client.callTool(
            const CallToolRequest(name: 'graph'),
          );
          expect(result.isError, true);
          final message = (result.content.single as TextContent).text;
          expect(message, startsWith('${paths.first}: '));
          expect(message, contains('broken.md'));
          expect(message, contains('okf/invalid-utf8'));
          await broken.delete();
          expect(
            (await client.callTool(
              const CallToolRequest(name: 'graph'),
            )).isError,
            isNot(true),
          );
          expect(knowledge.calls, isEmpty);
        },
      );

      test(
        'missing and stale bundles fail search without partial output or implicit indexing',
        () async {
          final missing = Directory(p.join(project.path, paths.first));
          await missing.delete(recursive: true);
          final absent = await client.callTool(
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'caching'},
            ),
          );
          expect(absent.isError, true);
          expect(
            (absent.content.single as TextContent).text,
            contains('does not exist'),
          );
          expect(knowledge.calls, isEmpty);
          await missing.create(recursive: true);
          knowledge.failSearch = true;
          final stale = await client.callTool(
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'caching'},
            ),
          );
          expect(stale.isError, true);
          expect(
            (stale.content.single as TextContent).text,
            contains('wayfinder index'),
          );
          expect(
            knowledge.calls.every((call) => call.startsWith('searchBundles:')),
            isTrue,
          );
          knowledge.failSearch = false;
          expect(
            (await client.callTool(
              const CallToolRequest(name: 'index'),
            )).isError,
            isNot(true),
          );
          expect(
            (await client.callTool(
              const CallToolRequest(
                name: 'search',
                arguments: {'query': 'caching'},
              ),
            )).isError,
            isNot(true),
          );
        },
      );

      test(
        'discovery follows configuration edits and supports conventional knowledge fallback',
        () async {
          await configure(['knowledge']);
          final selected =
              ((await client.callTool(
                        const CallToolRequest(
                          name: 'search',
                          arguments: {'query': 'caching'},
                        ),
                      )).content.single
                      as TextContent)
                  .text;
          expect(
            selected,
            contains('### knowledge/guide.md:1-2 [knowledge; stable; match]'),
          );
          expect(selected, isNot(contains('shared-kit')));
          await File(p.join(project.path, 'wayfinder.json')).delete();
          final fallback =
              ((await client.callTool(
                        const CallToolRequest(
                          name: 'search',
                          arguments: {'query': 'caching'},
                        ),
                      )).content.single
                      as TextContent)
                  .text;
          expect(fallback, selected);
        },
      );
    });
  }

  test('graph load findings are a tool error', () async {
    final temp = await Directory.systemTemp.createTemp('wayfinder-mcp-graph-');
    addTearDown(() => temp.delete(recursive: true));
    await File('${temp.path}/broken.md').writeAsBytes(const [0xff, 0xfe]);
    final incoming = StreamController<List<int>>();
    addTearDown(() => incoming.close());
    final outgoing = StreamController<List<int>>();
    addTearDown(() => outgoing.close());
    final serverTransport = IOStreamTransport(
      stream: incoming.stream,
      sink: outgoing.sink,
    );
    final serving = WayfinderMcpServer(
      rootPath: temp.path,
      knowledge: _Knowledge(),
    ).serve(transport: serverTransport);
    final client = McpClient(
      const Implementation(name: 'wayfinder-test', version: '1.0.0'),
    );
    await client.connect(
      IOStreamTransport(stream: outgoing.stream, sink: incoming.sink),
    );
    addTearDown(() async {
      await client.close();
      await serverTransport.close();
      await serving;
    });
    final result = await client.callTool(const CallToolRequest(name: 'graph'));
    expect(result.isError, true);
    expect(
      (result.content.single as TextContent).text,
      contains('okf/invalid-utf8'),
    );
  });

  test(
    'explicit bundle retains project-relative citation prefix from sibling, parent, or bundle directories',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'wayfinder-mcp-explicit-subdir-',
      );
      addTearDown(() => project.delete(recursive: true));
      await Directory(p.join(project.path, '.git')).create();
      final siblingDir = await Directory(
        p.join(project.path, 'src', 'app'),
      ).create(recursive: true);
      final docsDir = await Directory(
        p.join(project.path, 'docs'),
      ).create(recursive: true);
      final bundle = await Directory(
        p.join(docsDir.path, 'knowledge'),
      ).create(recursive: true);
      for (final workingDir in [siblingDir, docsDir, bundle]) {
        final knowledge = _HitKnowledge();
        final incoming = StreamController<List<int>>();
        addTearDown(() => incoming.close());
        final outgoing = StreamController<List<int>>();
        addTearDown(() => outgoing.close());
        final serverTransport = IOStreamTransport(
          stream: incoming.stream,
          sink: outgoing.sink,
        );
        final serving = WayfinderMcpServer(
          rootPath: bundle.path,
          workingDirectory: workingDir,
          knowledge: knowledge,
        ).serve(transport: serverTransport);
        final client = McpClient(
          const Implementation(name: 'subdir-test', version: '1.0.0'),
        );
        await client.connect(
          IOStreamTransport(stream: outgoing.stream, sink: incoming.sink),
        );
        try {
          final result = await client.callTool(
            const CallToolRequest(
              name: 'search',
              arguments: {'query': 'caching'},
            ),
          );
          expect(result.isError, isNot(true));
          final text = (result.content.single as TextContent).text;
          final expectedPrefix = workingDir.path == siblingDir.path
              ? 'docs/knowledge/'
              : 'knowledge/';
          expect(
            text,
            contains('### ${expectedPrefix}guide.md:1-2 [stable; match]'),
            reason: 'workingDirectory=${workingDir.path}',
          );
          final cliOut = <String>[];
          final cli = WayfinderCli(
            out: cliOut.add,
            workingDirectory: workingDir,
            knowledge: () => knowledge,
            notices: false,
          );
          final relativeBundle = p.relative(bundle.path, from: workingDir.path);
          expect(
            await cli.run(['search', relativeBundle, 'caching']),
            0,
            reason: 'CLI relative workingDirectory=${workingDir.path}',
          );
          expect(cliOut.single, text);
        } finally {
          await client.close();
          await serverTransport.close();
          await serving;
        }
      }
    },
  );
}

Map<String, Object?> _payload(CallToolResult result) =>
    Map<String, Object?>.from(
      jsonDecode((result.content.single as TextContent).text) as Map,
    );

Future<CallToolResult> _index(McpClient client, Object token) => client.request(
  JsonRpcCallToolRequest(
    id: -1,
    params: const CallToolRequest(name: 'index').toJson(),
    meta: {'progressToken': token},
  ),
  CallToolResult.fromJson,
);

class _ProgressTransport extends IOStreamTransport {
  _ProgressTransport({required super.stream, required super.sink});

  final events = <ProgressNotification>[];
  Future<void> Function()? beforeProgress;

  List<String?> messages(Object token) {
    final matching = events.where((event) => event.progressToken == token);
    expect(matching.map((event) => event.progress), [
      for (var i = 1; i <= matching.length; i++) i,
    ]);
    expect(matching.map((event) => event.total), everyElement(isNull));
    return matching.map((event) => event.message).toList();
  }

  @override
  Future<void> send(JsonRpcMessage message, {int? relatedRequestId}) async {
    if (message is JsonRpcNotification &&
        message.method == 'notifications/progress') {
      events.add(ProgressNotification.fromJson(message.params!));
      await beforeProgress?.call();
    }
    await super.send(message, relatedRequestId: relatedRequestId);
  }
}

class _Knowledge extends WayfinderKnowledgeStore {
  _Knowledge()
    : super(
        dataDirectory: Directory.systemTemp,
        encoder: DeterministicEncoderProvider(),
      );
  final calls = <String>[];
  final indexStarted = Completer<void>();
  Completer<void>? finishIndex;
  bool indexFinished = false;
  bool current = false;
  Future<void> Function(ProjectBundle, void Function(IndexProgress)?)? onIndex;
  bool failSearch = false;
  bool disposed = false;

  /// Runs in [search] and [searchBundle], with the call's cancellation,
  /// before they answer.
  Future<void> Function(WayfinderCancellation? cancel)? onSearch;

  @override
  Future<void> dispose() async {
    disposed = true;
    await super.dispose();
  }

  List<KnowledgeInputDiagnostic> warnings = const [];

  @override
  Future<KnowledgeProjectSearch> search(
    List<ProjectBundle> bundles,
    String query, {
    int limit = 5,
    KnowledgeMetadataFilter? filters,
    StaleIndexPolicy stale = StaleIndexPolicy.refuse,
    WayfinderCancellation? cancel,
  }) async {
    calls.add(
      'searchBundles:${bundles.map((b) => b.root).join(',')}:$query:$limit',
    );
    await onSearch?.call(cancel);
    if (failSearch) {
      throw const WayfinderException('index-stale', 'Index is stale.');
    }
    return KnowledgeProjectSearch(bundles, [
      for (final bundle in bundles)
        KnowledgeSearchResponse(
          matches: [
            SearchResult(
              chunk: Chunk(
                sourcePath: 'guide.md',
                lineStart: 1,
                lineEnd: 2,
                content: 'Caching guidance',
                type: 'paragraph',
              ),
              embedding: null,
              similarity: bundle.name == 'knowledge' ? 0.9 : 0.5,
            ),
          ],
          context: [],
          notices: [],
        ),
    ], limit: limit);
  }

  @override
  Future<WayfinderIndexResult> index(
    ProjectBundle bundle, {
    bool force = false,
    void Function(IndexProgress progress)? onProgress,
    WayfinderCancellation? cancel,
  }) async {
    calls.add('index:${bundle.root}');
    if (!indexStarted.isCompleted) indexStarted.complete();
    if (onIndex != null) await onIndex!(bundle, onProgress);
    await finishIndex?.future;
    indexFinished = true;
    return WayfinderIndexResult(
      bundle: bundle.root,
      index: 'fixture-index',
      warnings: warnings,
      current: current,
      embeddedChunks: current ? 0 : 3,
      removedChunks: 0,
      writtenChunks: current ? 0 : 3,
      elapsedMs: 0,
    );
  }

  @override
  Future<KnowledgeBundleSearch> searchBundle(
    ProjectBundle bundle,
    String query, {
    int limit = 5,
    KnowledgeMetadataFilter? filters,
    StaleIndexPolicy stale = StaleIndexPolicy.refuse,
    WayfinderCancellation? cancel,
  }) async {
    calls.add('search:${bundle.root}:$query:$limit');
    await onSearch?.call(cancel);
    if (failSearch) {
      throw const WayfinderException('index-stale', 'Index is stale.');
    }
    return KnowledgeBundleSearch(
      bundle,
      KnowledgeSearchResponse(
        matches: [],
        context: [],
        notices: [
          KnowledgeNotice(
            KnowledgeNoticeCode.unresolvedRelationship,
            'fixture notice',
          ),
        ],
      ),
    );
  }
}

class _HitKnowledge extends _Knowledge {
  @override
  Future<KnowledgeBundleSearch> searchBundle(
    ProjectBundle bundle,
    String query, {
    int limit = 5,
    KnowledgeMetadataFilter? filters,
    StaleIndexPolicy stale = StaleIndexPolicy.refuse,
    WayfinderCancellation? cancel,
  }) async {
    final hit = SearchResult(
      chunk: Chunk(
        sourcePath: 'guide.md',
        lineStart: 1,
        lineEnd: 2,
        content: 'Caching guidance',
        type: 'paragraph',
      ),
      embedding: null,
      similarity: 0.9,
    );
    return KnowledgeBundleSearch(
      bundle,
      KnowledgeSearchResponse(
        matches: [hit],
        context: [KnowledgeContextHit(hit, 'match')],
        notices: const [],
      ),
    );
  }
}

/// The resolver the server uses by default.
WayfinderProfileResolver _defaultResolver() =>
    WayfinderProfileResolver(dataDirectory: WayfinderDataDirectory.resolve());
