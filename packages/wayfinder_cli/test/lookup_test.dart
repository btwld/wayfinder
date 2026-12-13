import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder_cli/src/cli.dart';

void main() {
  late Directory project;
  late File guide;
  late WayfinderCli cli;
  late List<String> out;
  late List<String> err;
  const header = '---\ntype: Guide\n---\n';
  var notices = 0;
  setUp(() async {
    project = await Directory.systemTemp.createTemp('lookup-cli-');
    final bundle = await Directory(p.join(project.path, 'knowledge')).create();
    guide = File(p.join(bundle.path, 'one.md'));
    await guide.writeAsString('${header}OQ-740\nSee OQ-74.\nOQ-74 again\n');
    await File(
      p.join(bundle.path, 'archive.md'),
    ).writeAsString('---\ntype: Guide\nstatus: deprecated\n---\nOQ-74\n');
    out = [];
    err = [];
    notices = 0;
    cli = WayfinderCli(
      out: out.add,
      err: err.add,
      workingDirectory: project,
      notices: true,
      releases: () {
        notices++;
        throw StateError('unexpected update check');
      },
      knowledge: () => throw StateError('lookup opened retrieval'),
      profileResolver: () => throw StateError('lookup resolved a Profile'),
    );
  });
  tearDown(() async {
    await project.delete(recursive: true);
    expect(notices, 0);
  });
  Map<String, Object?> result() =>
      jsonDecode(out.single) as Map<String, Object?>;
  test(
    'project scope and default history, explicit scope and status before limit',
    () async {
      expect(await cli.run(['lookup', 'OQ-74', '--bundle=knowledge']), 0);
      expect(
        out.single,
        '3 of 3 matching lines.\nknowledge/archive.md:5: OQ-74\nknowledge/one.md:5: See OQ-74.\nknowledge/one.md:6: OQ-74 again',
      );
      out.clear();
      expect(
        await cli.run([
          'lookup',
          'knowledge',
          'OQ-74',
          '--limit=1',
          '--status=stable',
          '--output=json',
        ]),
        0,
      );
      expect(result(), {
        'schema_version': '1',
        'literal': 'OQ-74',
        'cell': false,
        'total': 2,
        'returned': 1,
        'has_more': true,
        'matches': [
          {
            'bundle': 'knowledge',
            'path': 'one.md',
            'line': 5,
            'status': 'stable',
            'text': 'See OQ-74.',
          },
        ],
      });
      expect(err, isEmpty);
    },
  );
  test(
    'complete table rows include the answer and preserve source coordinates',
    () async {
      final row = '| WBS 3.5 | ${'detail ' * 800} | 33 |';
      await guide.writeAsString(
        '${header}WBS 3.5\n\n| Task | Notes | Bay |\n| --- | --- | --- |\n| WBS 3.50 | old | 99 |\n$row\n',
      );
      expect(
        await cli.run(['lookup', 'WBS 3.5', '--cell', '--output', 'json']),
        0,
      );
      expect(result()['cell'], true);
      expect(result()['matches'], [
        {
          'bundle': 'knowledge',
          'path': 'one.md',
          'line': 9,
          'status': 'stable',
          'text': row,
        },
      ]);
    },
  );
  test('control characters are escaped in text, original in JSON', () async {
    await guide.writeAsString('${header}A3\t\u001b[31mexample');
    expect(await cli.run(['lookup', 'A3']), 0);
    expect(out.single, contains(r'A3\t\u{001b}[31mexample'));
    out.clear();
    expect(await cli.run(['lookup', 'A3', '--output=json']), 0);
    final row = (result()['matches']! as List).single as Map<String, Object?>;
    expect(row['text'], 'A3\t\u001b[31mexample');
  });
  test(
    'no matches succeeds and malformed source refuses the whole scope',
    () async {
      expect(await cli.run(['lookup', 'missing', '--output=json']), 0);
      expect(result()['matches'], isEmpty);
      out.clear();
      await guide.writeAsString('no frontmatter');
      expect(await cli.run(['lookup', 'OQ-74', '--output=json']), 1);
      expect(result()['error'], 'query-refused');
      expect(result(), isNot(contains('matches')));
      expect(err, isNotEmpty);
    },
  );
  test(
    'invalid requests use structured errors even on parse failures',
    () async {
      for (final args in [
        <String>[],
        [''],
        [' '],
        ['OQ-74', '--status= '],
        ['A3', '--unknown'],
        ['A3', '--limit=0'],
        ['A3', '--limit=101'],
        ['A3', '--limit=0x10'],
        ['A3', '--limit=no'],
        ['knowledge', 'OQ-74', '--bundle=knowledge'],
        ['A3', '--bundle=other'],
        ['missing', 'A3'],
        ['knowledge', 'WBS', '3.5'],
      ]) {
        out.clear();
        err.clear();
        expect(
          await cli.run(['lookup', ...args, '--output=json']),
          2,
          reason: args.toString(),
        );
        expect(result()['gate'], {'state': 'INCOMPLETE'});
        expect(err, hasLength(1));
      }
    },
  );
  test(
    'help advertises opt-in lookup without model or network access',
    () async {
      expect(await cli.run(['lookup', '--help']), 0);
      expect(out.single, contains('lookup [<bundle>] <literal>'));
      expect(out.single, contains('--cell'));
      expect(out.single, contains('--status'));
    },
  );
}
