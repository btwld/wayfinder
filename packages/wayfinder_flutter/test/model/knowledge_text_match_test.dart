import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:wayfinder_flutter/wayfinder_flutter.dart';

KnowledgeConcept _concept(
  String body, {
  String title = 'Title',
  String path = 'knowledge/a.md',
}) => KnowledgeConcept(
  bundle: 'knowledge',
  id: path,
  path: path,
  citation: '$path:1-1',
  title: title,
  type: 'Guide',
  status: 'stable',
  trust: KnowledgeTrust.unverified,
  frontmatter: const {},
  body: body,
  lineCount: 1,
);

/// The matching sections of one document.
List<KnowledgeSectionMatch> _sections(
  String body,
  String query, {
  String title = 'Title',
}) => [
  for (final match in knowledgeTextMatches([
    KnowledgeDocumentText(_concept(body, title: title)),
  ], query))
    ...match.sections,
];

/// [text] with [ranges] in brackets.
String _marked(String text, List<KnowledgeTextRange> ranges) {
  for (final (:start, :end) in ranges.reversed) {
    text = text.replaceRange(start, end, '[${text.substring(start, end)}]');
  }
  return text;
}

List<String> _lines(String body, String query) => [
  for (final section in _sections(body, query))
    _marked(section.line, section.lineRanges),
];

void main() {
  group('a section', () {
    test('has its heading, and the line with the words marked', () {
      final section = _sections('''
Intro.

## Start a run

Choose a workflow, then start it. A Workflow run is never a task.

## Stop a run

Press Stop.
''', 'workflow').single;
      expect(section.heading, (text: 'Start a run', index: 0));
      expect(section.headingRanges, isEmpty);
      expect(
        _marked(section.line, section.lineRanges),
        'Choose a [workflow], then start it. A [Workflow] run is never a task.',
      );
    });

    test('must have every word of the query, in any case', () {
      const body = '''
# One

The gate opens.

An APPROVAL waits.

# Two

The gate opens.
''';
      expect(_sections(body, ' approval  Gate ').map((s) => s.heading?.text), [
        'One',
      ]);
      expect(_sections(body, 'approval zebra'), isEmpty);
      expect(_sections(body, '   '), isEmpty);
    });

    test('ends at the next heading of any level', () {
      expect(
        _sections('# One\n\ngate\n\n### Two\n\napproval', 'gate approval'),
        isEmpty,
      );
    });

    test('shows the line with the most words, and the phrase before that', () {
      expect(
        _lines(
          'A gate.\n\nA gate for approval.\n\nAn approval gate.',
          'approval gate',
        ),
        ['An [approval] [gate].'],
      );
    });

    test('before the first heading has no heading', () {
      expect(_sections('A gate.\n\n# One', 'gate').single.heading, isNull);
    });

    test('matches on words in its heading, which are marked there', () {
      final [both, only, empty] = _sections('''
# Open the gate

First line.

An approval.

# Approval gate

First line.

# Gate approval
''', 'gate approval');
      expect(
        _marked(both.heading!.text, both.headingRanges),
        'Open the [gate]',
      );
      expect(_marked(both.line, both.lineRanges), 'An [approval].');
      expect(
        _marked(only.heading!.text, only.headingRanges),
        '[Approval] [gate]',
      );
      expect(_marked(only.line, only.lineRanges), 'First line.');
      expect(empty.line, isEmpty);
    });
  });

  group('the heading index', () {
    test('tells apart headings with the same text', () {
      expect(
        _sections(
          '# Why\n\ngate\n\n# How\n\n# Why\n\ngate',
          'gate',
        ).map((s) => s.heading),
        [(text: 'Why', index: 0), (text: 'Why', index: 2)],
      );
    });

    test(
      'counts a first heading that repeats the title, which is no heading',
      () {
        const body = '\n# The `gate`\n\nA gate.\n\n## Use\n\nA gate.';
        final sections = _sections(body, 'gate', title: 'The gate');
        expect(sections.map((s) => s.heading), [null, (text: 'Use', index: 1)]);
        expect(
          _sections('# The gate\n\nText.', 'gate', title: 'The gate'),
          isEmpty,
        );
        expect(
          _sections(body, 'gate', title: 'Other').first.heading?.text,
          'The gate',
        );
      },
    );

    test('drops only a first heading of level one that repeats the title', () {
      for (final (body, title) in [
        ('## The gate', 'The gate'),
        ('Intro.\n\n# The gate', 'The gate'),
      ]) {
        expect(_sections(body, 'gate', title: title).single.heading, (
          text: 'The gate',
          index: 0,
        ));
      }
      expect(_sections('# The `gate`', 'gate', title: 'The `gate`'), isEmpty);
    });

    test('does not count a heading inside a quote or a code block', () {
      expect(
        _sections(
          '> # Quoted\n\n```\n# code\n```\n\n# Real\n\ngate',
          'gate',
        ).single.heading,
        (text: 'Real', index: 0),
      );
    });
  });

  group('the text', () {
    test('has no link addresses or Markdown signs', () {
      const body =
          'See **the** [gate `x`](https://hidden.example/a) &amp; '
          '![a door](hidden.png) now.[^1]\n\n[^1]: A note.';
      expect(_lines(body, 'gate'), ['See the [gate] x & a door now.']);
      expect(_lines(body, 'hidden'), isEmpty);
      expect(_lines(body, '**'), isEmpty);
      expect(_lines(body, 'note'), ['A [note].']);
    });

    test('has no footnote references, also side by side', () {
      const body = 'A gate.[^a][^b] Next.\n\n[^a]: One.\n[^b]: Two.';
      expect(_lines(body, 'gate'), ['A [gate]. Next.']);
      expect(_lines('Use `[^a]<br>` here.', '[^a]<br>'), [
        'Use [[^a]<br>] here.',
      ]);
    });

    test('is one line for a paragraph, list item, table row or code line', () {
      expect(_lines('one gate\nand two', 'gate'), ['one [gate] and two']);
      expect(_lines('- a\n- [ ] gate\n  - b', 'gate'), ['[gate]']);
      expect(
        _lines('| ID | Story |\n| --- | --- |\n| T1 | a<br>gate |', 'gate'),
        ['T1 · a [gate]'],
      );
      expect(_lines('```dart\nfinal a;\n  gate();\n```', 'gate'), [
        '[gate]();',
      ]);
    });

    test('takes a query as plain text, not as a pattern', () {
      expect(_lines('It is DEC-100 (final).', 'dec-100 (final)'), [
        'It is [DEC-100] [(final)].',
      ]);
      expect(_lines('Any text.', '.*'), isEmpty);
    });

    test('marks the right letters after one that is longer in lowercase', () {
      expect(_lines('İİİ gate', 'gate'), ['İİİ [gate]']);
      expect(_lines('In İstanbul.', 'İSTANBUL'), ['In [İstanbul].']);
    });

    test('marks all of two words that overlap', () {
      expect(_lines('A foobar.', 'foo oobar'), ['A [foobar].']);
      expect(_lines('A payment.', 'pay payment'), ['A [payment].']);
    });
  });

  group('a long line', () {
    test('is cut on both sides, with the words near its start', () {
      final [line] = _lines(
        '${'word ' * 100}approval ${'word ' * 100}approval gate '
            '${'word ' * 100}',
        'approval gate',
      );
      expect(line, startsWith('…word'));
      expect(line.indexOf('[approval] [gate]'), inInclusiveRange(1, 45));
      expect(line, endsWith('word…'));
      expect(line.length, lessThan(260));
    });

    test('never splits a character that takes two code units', () {
      final emoji = '😀' * 300;
      for (final pad in ['', 'x']) {
        final [line] = _lines('$emoji${pad}gate$pad$emoji', 'gate');
        expect(line, contains('[gate]'));
        expect(line.runes.any((r) => r >= 0xD800 && r <= 0xDFFF), isFalse);
      }
    });
  });

  test('documents with the phrase come first, then those with more sections, '
      'then by path', () {
    KnowledgeDocumentText document(String name, String body) =>
        KnowledgeDocumentText(_concept(body, path: 'knowledge/$name.md'));
    const apart = 'gate, then approval';
    final matches = knowledgeTextMatches([
      document('d', apart),
      document('c', apart),
      document('none', 'gate'),
      document('z', '# One\n\n$apart\n\n# Two\n\n$apart'),
      document('phrase', 'the approval\ngate'),
      document('phrase-in-heading', '# Approval gate'),
    ], 'approval gate');
    expect(matches.map((match) => match.concept.id), [
      'knowledge/phrase-in-heading.md',
      'knowledge/phrase.md',
      'knowledge/z.md',
      'knowledge/c.md',
      'knowledge/d.md',
    ]);
    expect(matches[2].sections, hasLength(2));
  });

  test('a host can parse and search in another isolate', () async {
    final concept = _concept('# One\n\nA gate.');
    final document = await Isolate.run(() => KnowledgeDocumentText(concept));
    final matches = await Isolate.run(
      () => knowledgeTextMatches([document], 'gate'),
    );
    expect(matches.single.sections.single.heading?.text, 'One');
  });
}
