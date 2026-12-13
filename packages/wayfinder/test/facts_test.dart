import 'dart:io';

import 'package:okf/okf_io.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/src/rules/body.dart';
import 'package:wayfinder/src/rules/evaluate.dart';
import 'package:wayfinder/src/rules/facts.dart';
import 'package:wayfinder/wayfinder.dart';

import 'support.dart';

final probe = ProfilePackage.parse(
  packageJson(
    id: 'probe',
    extra: {
      'types': [
        {'name': 'Guide', 'description': 'A guide'},
      ],
    },
    rules: [
      rule(
        'heading-context',
        message: 'A concept needs a level-one Context heading.',
        check: {
          'subject': 'concept',
          'schema': {
            'properties': {
              'headings': {
                'contains': {
                  'properties': {
                    'normalized': {'const': 'context'},
                  },
                },
              },
            },
          },
        },
        valid: [
          {
            'headings': [
              {'value': ' CONTEXT ', 'normalized': 'context'},
            ],
          },
        ],
        invalid: [
          {'headings': <Object?>[]},
        ],
      ),
      rule(
        'body-link-bundle-relative',
        message:
            'Internal body links must be bundle-relative; found {failing}.',
        check: {
          'subject': 'concept',
          'each': 'edges',
          'failing_field': 'target',
          'schema': {
            'if': {
              'properties': {
                'origin': {'const': 'body'},
                'internal': {'const': true},
              },
            },
            'then': {
              'properties': {
                'bundle_relative': {'const': true},
              },
            },
          },
        },
        valid: [
          edge('body', '/a.md', 'resolved-concept'),
          edge('sources.resource', 'a.md', 'unresolved'),
        ],
        invalid: [edge('body', 'a.md', 'resolved-concept')],
      ),
      rule(
        'source-resource-resolved',
        message: 'Source resources must resolve; found {failing}.',
        check: {
          'subject': 'concept',
          'each': 'edges',
          'failing_field': 'target',
          'schema': {
            'if': {
              'properties': {
                'origin': {'const': 'sources.resource'},
              },
            },
            'then': {
              'properties': {
                'resolution': {
                  'enum': ['resolved-concept', 'resolved-asset'],
                },
              },
            },
          },
        },
        valid: [
          edge('sources.resource', '/a.md', 'resolved-concept'),
          edge('body', 'a.md', 'unresolved'),
        ],
        invalid: [edge('sources.resource', 'a.md', 'unresolved')],
      ),
      rule(
        'footnote-defined',
        message: 'Referenced footnotes must be defined; found {failing}.',
        check: {
          'subject': 'concept',
          'each': 'footnotes',
          'schema': {
            'if': {
              'properties': {
                'referenced': {'const': true},
              },
            },
            'then': {
              'properties': {
                'defined': {'const': true},
              },
            },
          },
        },
        valid: [
          footnote('a', referenced: true, defined: true),
          footnote('a', referenced: false, defined: true),
        ],
        invalid: [footnote('a', referenced: true, defined: false)],
      ),
      rule(
        'footnote-used',
        message: 'Defined footnotes must be referenced; found {failing}.',
        check: {
          'subject': 'concept',
          'each': 'footnotes',
          'schema': {
            'properties': {
              'referenced': {'const': true},
            },
          },
        },
        valid: [footnote('a', referenced: true, defined: true)],
        invalid: [footnote('a', referenced: false, defined: true)],
      ),
      rule(
        'deprecated-superseded',
        message: '{path} is deprecated but nothing supersedes it.',
        check: {
          'subject': 'concept',
          'schema': {
            'if': {
              'required': ['status'],
              'properties': {
                'status': {'const': 'deprecated'},
              },
            },
            'then': {
              'properties': {
                'inbound': {
                  'contains': {
                    'properties': {
                      'relationship': {'const': 'supersedes'},
                    },
                  },
                },
              },
            },
          },
        },
        valid: [
          {'status': 'stable', 'inbound': <Object?>[]},
          {
            'status': 'deprecated',
            'inbound': [
              {'relationship': 'supersedes', 'from': 'a.md'},
            ],
          },
        ],
        invalid: [
          {'status': 'deprecated', 'inbound': <Object?>[]},
        ],
      ),
      rule(
        'not-depended-on',
        message: '{path} must not be depended on; found {failing}.',
        check: {
          'subject': 'concept',
          'each': 'inbound',
          'failing_field': 'from',
          'schema': {
            'properties': {
              'relationship': {
                'not': {'const': 'depends-on'},
              },
            },
          },
        },
        valid: [
          {'relationship': 'supersedes', 'from': 'a.md'},
        ],
        invalid: [
          {'relationship': 'depends-on', 'from': 'a.md'},
        ],
      ),
    ],
  ),
);

Map<String, Object?> rule(
  String id, {
  required String message,
  required Map<String, Object?> check,
  required List<Object?> valid,
  required List<Object?> invalid,
}) => {
  'id': id,
  'category': 'linking',
  'severity': 'error',
  'status': 'stable',
  'description': message,
  'message': message,
  'check': check,
  'tests': {'valid': valid, 'invalid': invalid},
};

Map<String, Object?> edge(String origin, String target, String resolution) => {
  'origin': origin,
  'target': target,
  'resolution': resolution,
  'internal': resolution != 'external',
  'bundle_relative': target.startsWith('/'),
};

Map<String, Object?> footnote(
  String label, {
  required bool referenced,
  required bool defined,
}) => {
  'value': label,
  'referenced': referenced,
  'defined': defined,
  'is_source_id': false,
};

void main() {
  test('a footnote definition inside fenced code is not a definition', () {
    final footnotes = ParsedBody(
      [
        'Prose cites a source.[^real]',
        '',
        '```markdown',
        '[^fenced]: shown as an example, not defined',
        '```',
        '',
        '[^real]: the real definition',
      ].join('\n'),
    ).footnotes();
    expect(footnotes, [(label: 'real', referenced: true, defined: true)]);
  });

  for (final fence in [
    '```dart\n[^example]: code only\n',
    '~~~\n[^example]: code only\n',
    '````markdown\n```\n[^example]: code only\n',
    '```\n[^example]: code only\n``` text\n',
  ]) {
    test('an unclosed fence cannot supply a footnote definition: $fence', () {
      expect(ParsedBody('Claim.[^example]\n\n$fence').footnotes(), [
        (label: 'example', referenced: true, defined: false),
      ]);
    });
  }

  test('an unused quoted footnote remains a definition', () {
    expect(ParsedBody('> [^quoted]: retained definition\n').footnotes(), [
      (label: 'quoted', referenced: false, defined: true),
    ]);
  });

  test('a footnote definition inside a blockquote is a definition', () {
    final footnotes = ParsedBody(
      [
        'Prose cites a source.[^quoted]',
        '',
        '> [^quoted]: defined inside the quote',
      ].join('\n'),
    ).footnotes();
    expect(footnotes, [(label: 'quoted', referenced: true, defined: true)]);
  });

  late Directory bundle;

  setUp(() async {
    bundle = await Directory.systemTemp.createTemp('wayfinder-facts-');
  });

  tearDown(() => bundle.delete(recursive: true));

  Future<void> write(String path, String text) async {
    final file = File(p.joinAll([bundle.path, ...p.posix.split(path)]));
    await file.parent.create(recursive: true);
    await file.writeAsString(text);
  }

  Future<BundleFacts> project(ProfilePackage package) async {
    final loaded = await const OkfBundleLoader().inspect(bundle.path);
    return BundleFacts.project(
      loaded,
      profile: EffectiveProfile.compose([package]),
    );
  }

  Map<String, Object?> concept(BundleFacts facts, String path) => facts
      .of(SubjectKind.concept)
      .singleWhere((subject) => subject.locations['self'] == path)
      .facts;

  test('a non-finite frontmatter number reads as a string', () async {
    await write(
      'area/odd.md',
      '---\ntype: Guide\nweight: .inf\nratio: .nan\n---\n',
    );
    final frontmatter = (await project(probe))
        .of(SubjectKind.frontmatter)
        .singleWhere((subject) => subject.locations['self'] == 'area/odd.md')
        .facts;
    expect(frontmatter['weight'], 'Infinity');
    expect(frontmatter['ratio'], 'NaN');
  });

  group('over a bundle', () {
    setUp(() async {
      await write(
        'area/engine.md',
        [
          '---',
          'type: Guide',
          'status: stable',
          'sources:',
          '  - {id: s1, resource: spec.md}',
          'relationships:',
          '  - {relationship: supersedes, resource: /area/older.md}',
          '  - {relationship: depends-on, resource: /references/spec.md}',
          '  - {relationship: related-to, resource: /area/engine.md}',
          '---',
          '',
          '# Overview',
          '',
          '# Context',
          '',
          '## Details',
          '',
          '# Examples',
          '',
          '# Context',
          '',
          'Derived[^s1] with an aside[^note] and [a link](old.md) to',
          '[another](/area/older.md).',
          '',
          '[^s1]: The specification.',
          '[^orphan]: Nothing references this.',
        ].join('\n'),
      );
      await write(
        'area/older.md',
        '---\ntype: Guide\nstatus: deprecated\n---\n\n#  CONTEXT \n',
      );
      await write(
        'area/old.md',
        '---\ntype: Guide\nstatus: deprecated\n---\n\n'
            '## Context\n\n'
            '> # Context\n\n'
            '- # Context\n\n'
            '```markdown\n# Context\n```\n',
      );
      await write('references/spec.md', '---\ntype: Guide\n---\n\n# Context\n');
    });

    test('the concept facts carry headings, status, edges, footnotes and '
        'inbound relationships', () async {
      final facts = await project(probe);
      final engine = concept(facts, 'area/engine.md');
      expect(engine['status'], 'stable');
      expect(engine['headings'], [
        {'value': 'Overview', 'normalized': 'overview'},
        {'value': 'Context', 'normalized': 'context'},
        {'value': 'Examples', 'normalized': 'examples'},
        {'value': 'Context', 'normalized': 'context'},
      ]);
      expect(concept(facts, 'area/older.md')['headings'], [
        {'value': 'CONTEXT', 'normalized': 'context'},
      ]);
      expect(concept(facts, 'area/old.md')['headings'], isEmpty);
      expect(engine['footnotes'], [
        {
          'value': 's1',
          'referenced': true,
          'defined': true,
          'is_source_id': true,
        },
        {
          'value': 'note',
          'referenced': true,
          'defined': false,
          'is_source_id': false,
        },
        {
          'value': 'orphan',
          'referenced': false,
          'defined': true,
          'is_source_id': false,
        },
      ]);
      expect(
        engine['edges'],
        unorderedEquals([
          {
            'origin': 'body',
            'target': 'old.md',
            'resolution': 'resolved-concept',
            'internal': true,
            'bundle_relative': false,
          },
          {
            'origin': 'body',
            'target': '/area/older.md',
            'resolution': 'resolved-concept',
            'internal': true,
            'bundle_relative': true,
          },
          {
            'origin': 'sources.resource',
            'target': 'spec.md',
            'resolution': 'unresolved',
            'internal': true,
            'bundle_relative': false,
          },
        ]),
      );
      expect(
        engine['inbound'],
        isEmpty,
        reason: 'a self-reference is no backlink',
      );
      expect(concept(facts, 'area/older.md')['inbound'], [
        {'relationship': 'supersedes', 'from': 'area/engine.md'},
      ]);
      expect(concept(facts, 'references/spec.md')['inbound'], [
        {'relationship': 'depends-on', 'from': 'area/engine.md'},
      ]);
      expect(concept(facts, 'area/old.md')['inbound'], isEmpty);
    });

    test('the probe catalog reports each fact through its rule', () async {
      final facts = await project(probe);
      final findings = [
        for (final finding in evaluate(facts.profile, facts).findings)
          '${finding.id} ${finding.path}: ${finding.message}',
      ];
      expect(
        findings,
        unorderedEquals([
          'probe/heading-context area/old.md: A concept needs a level-one '
              'Context heading.',
          'probe/body-link-bundle-relative area/engine.md: Internal body links '
              'must be bundle-relative; found old.md.',
          'probe/source-resource-resolved area/engine.md: Source resources '
              'must resolve; found spec.md.',
          'probe/footnote-defined area/engine.md: Referenced footnotes must be '
              'defined; found note.',
          'probe/footnote-used area/engine.md: Defined footnotes must be '
              'referenced; found orphan.',
          'probe/deprecated-superseded area/old.md: area/old.md is deprecated '
              'but nothing supersedes it.',
          'probe/not-depended-on references/spec.md: references/spec.md must '
              'not be depended on; found area/engine.md.',
        ]),
      );
    });

    test(
      'a definition-only source id keeps the installed attribution rule quiet',
      () async {
        await write(
          'area/quiet.md',
          '---\ntype: Guide\nsources:\n  - {id: s1, resource: spec.md}\n---\n'
              '\n[^s1]: Defined, never referenced.\n',
        );
        await write(
          'area/loud.md',
          '---\ntype: Guide\nsources:\n  - {id: s1, resource: spec.md}\n---\n'
              '\nClaim[^s1] without a definition.\n',
        );
        final facts = await project(bitwild);
        final joins = [
          for (final finding in evaluate(facts.profile, facts).findings)
            if (finding.id == 'bitwild-profile/source-attribution-join')
              finding.path,
        ];
        expect(joins, ['area/loud.md']);
      },
    );
  });

  test(
    'root index links are resolved as OKF resolves links from the root',
    () async {
      await write('log.md', '# Bundle Update Log\n');
      await write(
        'index.md',
        [
          '---',
          'okf_version: "0.2"',
          '---',
          '',
          '[a](./log.md) [b](log.md#top) [c](/log.md?v=1) [d](https://e.test/)',
          '[e](#top) [f](../outside.md) [g](a/../log.md) [h](mailto:x@e.test)',
        ].join('\n'),
      );
      final root = (await project(probe)).of(SubjectKind.root).single.facts;
      expect(root['has_concepts'], isFalse);
      expect(root['index_links'], [
        'log.md',
        'log.md',
        'log.md',
        'https://e.test/',
        'index.md',
        '../outside.md',
        'log.md',
        'mailto:x@e.test',
      ]);
    },
  );

  test('failing_field needs an each fact', () {
    expect(
      () => ProfilePackage.parse(
        packageJson(
          rules: [
            rule(
              'a',
              message: 'm',
              check: {
                'subject': 'concept',
                'failing_field': 'target',
                'schema': true,
              },
              valid: [<String, Object?>{}],
              invalid: [<String, Object?>{}],
            ),
          ],
        ),
      ),
      throwsA(
        isA<ProfilePackageException>().having(
          (error) => error.where,
          'where',
          'rules[0].check.failing_field',
        ),
      ),
    );
  });
}
