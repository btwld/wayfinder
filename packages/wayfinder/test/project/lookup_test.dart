import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/project.dart';

void main() {
  late Directory temp;
  late ProjectBundle bundle;
  ProjectBundle scope(String name) =>
      ProjectBundle(name, name, p.join(temp.path, name));

  Future<void> write(String path, String text, {String? root}) async {
    final file = File(p.join(root ?? bundle.root, path));
    await file.parent.create(recursive: true);
    await file.writeAsString(text);
  }

  const header = '---\ntype: Guide\n---\n';
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('lookup-');
    bundle = scope('knowledge');
  });
  tearDown(() => temp.delete(recursive: true));

  test(
    'IDs use literal, Unicode-aware boundaries and complete physical lines',
    () async {
      final lines = [
        '---',
        'type: Guide',
        'title: A3',
        '---',
        '',
        'A30 a3 A3-2 X-A3 _A3 x.A3 A3.1 A3_B αA3 A3界',
        'A3, then (A3).',
        'WBS 3.50 WBS 3.5.1 WBS 3x5',
        'See WBS 3.5.',
        'FR-NAT-005-B OQ-740',
        '  | FR-NAT-005 | OQ-74 |  ',
        'Test ID+3 and Z[1].',
      ];
      for (final ending in ['\n', '\r\n', '\r']) {
        await write('a.md', '\ufeff${lines.join(ending)}');
        for (final entry in {
          'A3': [3, 7],
          'WBS 3.5': [9],
          'FR-NAT-005': [11],
          'OQ-74': [11],
          'ID+3': [12],
          'Z[1]': [12],
          'missing': <int>[],
        }.entries) {
          final result = await lookupWayfinderLiteral([bundle], entry.key);
          expect(result.total, entry.value.length, reason: entry.key);
          expect(result.matches.map((hit) => hit.line), entry.value);
          for (final hit in result.matches) {
            expect(hit.text, lines[hit.line - 1]);
            expect(hit.status, 'stable');
          }
        }
      }
    },
  );

  test(
    'eligibility precedes the global limit and ordering is deterministic',
    () async {
      final other = scope('other');
      await write('a.md', '---\ntype: Guide\nstatus: deprecated\n---\nA3');
      await write('z.md', '${header}A3 first\nA3 second');
      await write('b.md', '---\ntype: Guide\nstatus: custom\n---\nA3');
      await write('a.md', '${header}A3', root: other.root);
      final all = await lookupWayfinderLiteral([other, bundle], 'A3');
      expect(all.matches.map((h) => h.status), [
        'deprecated',
        'custom',
        'stable',
        'stable',
        'stable',
      ]);
      expect(all.matches.last.bundle, 'other');
      final page = await lookupWayfinderLiteral(
        [other, bundle],
        'A3',
        filters: KnowledgeMetadataFilter(statuses: {'stable'}),
        limit: 1,
      );
      expect(page.total, 3);
      expect(page.matches.single, (
        bundle: 'knowledge',
        path: 'z.md',
        line: 4,
        text: 'A3 first',
        status: 'stable',
      ));
      expect(() => page.matches.clear(), throwsUnsupportedError);
      await write('b.md', '---\ntype: Guide\nstatus: 1\n---\nA3');
      expect(
        (await lookupWayfinderLiteral([bundle], 'A3')).matches[1].status,
        isNull,
      );
    },
  );

  test(
    'only live concept sources participate, without writing a lock',
    () async {
      await write('one.md', '${header}A3');
      await write('index.md', '# Index\n* [A3](one.md) - Guide.\n');
      await write('notes.txt', 'A3');
      await write('hidden.md', '${header}A3', root: temp.path);
      if (!Platform.isWindows) {
        await Link(
          p.join(bundle.root, 'linked.md'),
        ).create(p.join(temp.path, 'hidden.md'));
      }
      expect(
        (await lookupWayfinderLiteral([bundle], 'A3')).matches.single.path,
        'one.md',
      );
      await write('one.md', '${header}updated');
      expect((await lookupWayfinderLiteral([bundle], 'A3')).total, 0);
      expect(File(p.join(bundle.root, '.okf.lock')).existsSync(), isFalse);
    },
  );

  test('malformed later bundle refuses a complete first page', () async {
    final other = scope('other');
    await write('one.md', '${header}A3');
    await write('broken.md', 'no frontmatter', root: other.root);
    await expectLater(
      lookupWayfinderLiteral([bundle, other], 'A3', limit: 1),
      throwsA(isA<WayfinderQueryRefused>()),
    );
  });

  test(
    'the output bound refuses an oversized page without clipping source lines',
    () async {
      final status = 'x' * 45000;
      await write(
        'one.md',
        '---\ntype: Guide\nstatus: $status\n---\n${'A3\n' * 100}',
      );
      final first = await lookupWayfinderLiteral([bundle], 'A3', limit: 1);
      expect(first.total, 100);
      expect(first.matches.single.status, status);
      await expectLater(
        lookupWayfinderLiteral([bundle], 'A3', limit: 100),
        throwsA(
          isA<WayfinderException>().having(
            (e) => e.code,
            'code',
            'lookup-result-limit',
          ),
        ),
      );
    },
  );

  test('invalid input and cancellation fail before reading', () async {
    Matcher code(String value) =>
        throwsA(isA<WayfinderException>().having((e) => e.code, 'code', value));
    for (final literal in ['', ' ', 'A3\nA4', ' A3', 'x\u0000', '***']) {
      await expectLater(
        lookupWayfinderLiteral([bundle], literal),
        code('query-invalid'),
      );
    }
    for (final limit in [0, 101]) {
      await expectLater(
        lookupWayfinderLiteral([bundle], 'A3', limit: limit),
        code('query-invalid'),
      );
    }
    final cancel = WayfinderCancellationController()..cancel();
    await expectLater(
      lookupWayfinderLiteral([bundle], 'A3', cancel: cancel),
      code('cancelled'),
    );
  });
}
