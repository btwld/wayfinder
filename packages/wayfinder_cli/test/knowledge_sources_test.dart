import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/project.dart';
import 'package:wayfinder/wayfinder.dart';
import 'package:wayfinder_cli/src/cli.dart';
import 'package:wayfinder_cli/src/mcp_server.dart';
import 'package:wayfinder_drift/wayfinder_drift.dart';
import 'package:wayfinder_embeddings/knowledge_store.dart';
import 'package:wayfinder_embeddings/testing.dart';

import 'support.dart';

const _copy = '.wayfinder/knowledge/handbook/bundles/team';

/// The command and the MCP server over a project that reads knowledge from
/// another repository, which `package:wayfinder`'s own tests cover in depth.
void main() {
  late Directory temp;
  late Directory project;
  late Directory data;
  late Directory repository;
  late List<String> output;
  late List<String> errors;
  late WayfinderCli cli;

  WayfinderKnowledgeStore store() => WayfinderKnowledgeStore(
    dataDirectory: data,
    encoder: DeterministicEncoderProvider(
      create: () => DeterministicTestEmbedder(vectorOf: keywordVector),
    ),
    formats: const [SqliteGenerationFormat()],
  );

  Future<void> write(Directory root, String path, String text) async {
    final file = File(p.join(root.path, path));
    await file.parent.create(recursive: true);
    await file.writeAsString(text);
  }

  Future<void> git(List<String> arguments) async {
    final result = await Process.run(
      'git',
      arguments,
      workingDirectory: repository.path,
    );
    if (result.exitCode != 0) throw StateError('${result.stderr}');
  }

  Future<void> configure(List<String> sources) async {
    final editor = WayfinderConfigEditor.empty();
    for (final id in sources) {
      editor.setKnowledgeSource(
        KnowledgeSourceId.parse(id),
        WayfinderKnowledgeSource(
          git: id == 'handbook' ? repository.path : p.join(temp.path, 'absent'),
          ref: 'main',
          bundles: const ['bundles/team'],
        ),
      );
    }
    await write(project, 'wayfinder.json', editor.encode(minimal: true));
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('wayfinder-cli-sources-');
    temp = Directory(await temp.resolveSymbolicLinks());
    project = await Directory(p.join(temp.path, 'project')).create();
    data = Directory(p.join(temp.path, 'data'));
    repository = await Directory(p.join(temp.path, 'repository')).create();
    await git(['init', '-q', '-b', 'main']);
    await git(['config', 'user.email', 'test@example.test']);
    await git(['config', 'user.name', 'Wayfinder Test']);
    await write(
      repository,
      'bundles/team/recovery.md',
      '---\ntype: Guide\n---\n\n# Recovery\n\nReset a password.\n',
    );
    await git(['add', '-A']);
    await git(['commit', '-q', '-m', 'Knowledge']);
    await write(
      project,
      'knowledge/weather.md',
      '---\ntype: Guide\n---\n\n# Weather\n\nRain.\n',
    );
    output = [];
    errors = [];
    final knowledge = store();
    addTearDown(knowledge.dispose);
    cli = WayfinderCli(
      out: output.add,
      err: errors.add,
      knowledge: () => knowledge,
      notices: false,
      workingDirectory: project,
      profileResolver: () => WayfinderProfileResolver(dataDirectory: data),
    );
  });

  tearDown(() => temp.delete(recursive: true));

  Future<Object?> json(List<String> arguments, {int exitCode = 0}) async {
    output.clear();
    expect(await cli.run([...arguments, '--output=json']), exitCode);
    return jsonDecode(output.single);
  }

  test('get copies the sources and says what it did', () async {
    await configure(['handbook']);
    expect(await cli.run(['get']), 0);
    expect(output.first, startsWith('Knowledge sources resolved for '));
    expect(output.last, 'Copied knowledge source handbook → $_copy');
    output.clear();
    expect(await cli.run(['get']), 0);
    expect(output.first, startsWith('Knowledge sources already current for '));
    expect(output.last, 'Current knowledge source handbook → $_copy');
    expect(errors, isEmpty);
  });

  test('get reports a source that fails, and exits with 2 after the '
      'others', () async {
    await configure(['absent', 'handbook']);
    expect(await cli.run(['get']), 2);
    expect(output.last, 'Copied knowledge source handbook → $_copy');
    expect(
      errors.single,
      allOf(
        startsWith('wayfinder: Knowledge source absent: '),
        contains(p.join(temp.path, 'absent')),
      ),
    );
    final result = await json(['get'], exitCode: 2) as Map;
    final [absent, handbook] = result['knowledge_sources'] as List;
    expect(absent, containsPair('id', 'absent'));
    expect((absent as Map)['problem'], isNotNull);
    expect(handbook, containsPair('bundles', [_copy]));
  });

  test('index, search, lookup and query read the copies, and warn about a '
      'source without one', () async {
    await configure(['handbook']);
    expect(await cli.run(['get']), 0);
    await configure(['absent', 'handbook']);
    final warning = allOf(
      startsWith('Warning: Knowledge source absent: '),
      endsWith('Run wayfinder get.'),
    );
    expect(await cli.run(['index']), 0);
    for (final (arguments, rows) in [
      (['search', 'password', '--limit=1'], 'matches'),
      (['lookup', 'password'], 'matches'),
      (['query', '--type=Guide'], 'rows'),
    ]) {
      errors.clear();
      final result = await json(arguments) as Map;
      expect(jsonEncode(result[rows]), contains(_copy), reason: '$arguments');
      expect(errors, [warning], reason: '$arguments');
    }
    errors.clear();
    await json(['lookup', 'Rain', '--bundle=knowledge']);
    expect(errors, isEmpty);
  });

  test('the MCP tools read the copies, except validate, and name a source '
      'without one', () async {
    await configure(['handbook']);
    expect(await cli.run(['get']), 0);
    await configure(['absent', 'handbook']);

    final incoming = StreamController<List<int>>();
    final outgoing = StreamController<List<int>>();
    final transport = IOStreamTransport(
      stream: incoming.stream,
      sink: outgoing.sink,
    );
    final serving = WayfinderMcpServer(
      workingDirectory: project,
      knowledge: store(),
    ).serve(transport: transport);
    final client = McpClient(
      const Implementation(name: 'wayfinder-test', version: '1.0.0'),
    );
    await client.connect(
      IOStreamTransport(stream: outgoing.stream, sink: incoming.sink),
    );
    addTearDown(() async {
      await client.close();
      await transport.close();
      await serving;
      await incoming.close();
      await outgoing.close();
    });
    Future<String> call(
      String name, [
      Map<String, Object?> arguments = const {},
    ]) async {
      final result = await client.callTool(
        CallToolRequest(name: name, arguments: arguments),
      );
      final text = (result.content.single as TextContent).text;
      expect(result.isError, isNot(true), reason: '$name: $text');
      return text;
    }

    List<Object?> bundles(String report) => [
      for (final bundle in (jsonDecode(report) as Map)['bundles'] as List)
        (bundle as Map)['name'],
    ];
    final unread = [
      allOf(contains('source absent'), endsWith('Run wayfinder get.')),
    ];
    for (final name in ['index', 'graph']) {
      final report = await call(name);
      expect(bundles(report), ['handbook/team', 'knowledge']);
      expect((jsonDecode(report) as Map)['unread_sources'], unread);
    }
    final validated = await call('validate');
    expect(bundles(validated), ['knowledge']);
    expect(jsonDecode(validated), isNot(contains('unread_sources')));

    final found = await call('search', {'query': 'password', 'limit': 1});
    expect(found, contains('recovery.md'));
    expect(found.split('\n\n').last, unread.single);

    final rows =
        jsonDecode(
              await call('query', {
                'query': {
                  'where': {
                    'types': ['Guide'],
                  },
                },
              }),
            )
            as Map;
    expect(rows['rows'], hasLength(2));
    expect(rows['unread_sources'], unread);
  });
}
