import 'dart:convert';

import 'package:test/test.dart';
import 'package:wayfinder/wayfinder.dart';

const _git = 'https://example.test/handbook.git';

Map<String, Object?> _source({
  Object? git = _git,
  Object? ref = 'main',
  Object? bundles = const ['bundles/team'],
}) => {'git': git, 'ref': ref, 'bundles': bundles};

WayfinderProjectConfig _parse(Map<String, Object?> sources) =>
    WayfinderProjectConfig.parse(
      jsonEncode({'version': 1, 'knowledge_sources': sources}),
    );

Matcher _refused(String message) => throwsA(
  isA<WayfinderConfigException>().having(
    (error) => error.message,
    'message',
    message,
  ),
);

void main() {
  test('a file with only knowledge sources is a valid configuration', () {
    final config = _parse({
      'handbook': _source(bundles: ['./bundles/team/', 'bundles/product']),
    });
    expect(config.profiles, isEmpty);
    expect(config.bundles, isEmpty);
    final source =
        config.knowledgeSources[KnowledgeSourceId.parse('handbook')]!;
    expect(source.git, _git);
    expect(source.ref, 'main');
    expect(source.bundles, ['bundles/team', 'bundles/product']);
    expect(config.toJson(), {
      'version': 1,
      'knowledge_sources': {
        'handbook': _source(bundles: ['bundles/team', 'bundles/product']),
      },
    });
    expect(
      WayfinderProjectConfig.parse(config.encode()).toJson(),
      config.toJson(),
    );
  });

  test('a file names a Profile or a knowledge source', () {
    expect(
      () => WayfinderProjectConfig.parse('{"version": 1}'),
      _refused(
        'wayfinder.json is invalid at the root: must have profiles or '
        'knowledge_sources.',
      ),
    );
    expect(
      () => _parse({}),
      _refused(
        'wayfinder.json is invalid at /knowledge_sources: must not be empty.',
      ),
    );
  });

  test('a source may take a name reserved for Profiles, and no malformed '
      'one', () {
    expect(_parse({'okf': _source()}).knowledgeSources, hasLength(1));
    for (final id in ['Handbook', '../x', 'a' * 65]) {
      expect(() => _parse({id: _source()}), throwsA(isA<Exception>()));
      expect(() => KnowledgeSourceId.parse(id), throwsFormatException);
    }
  });

  test('a git address with credentials is refused', () {
    expect(
      () => _parse({
        'handbook': _source(git: 'https://user:secret@example.test/a.git'),
      }),
      _refused('knowledge_sources.handbook.git must not contain credentials.'),
    );
    expect(
      _parse({
        'handbook': _source(git: 'ssh://git@example.test/a.git'),
      }).knowledgeSources,
      hasLength(1),
    );
  });

  test('bundles are relative directories, none repeated or nested', () {
    const field = 'knowledge_sources.handbook.bundles';
    const at = 'wayfinder.json is invalid at /knowledge_sources/handbook';
    for (final (bundles, message) in [
      (<String>[], '$at/bundles: must not be empty.'),
      (
        ['../team'],
        '$at/bundles/0: must be a relative path without parent traversal.',
      ),
      (
        ['.'],
        '$at/bundles/0: must be a relative path without parent traversal.',
      ),
      (['./'], '$field must name a directory inside the repository.'),
      (['a', './a/'], '$field contains duplicate path ./a/.'),
      (
        ['a', 'a/b'],
        'The paths of knowledge_sources.handbook.bundles must not be nested.',
      ),
    ]) {
      expect(
        () => _parse({'handbook': _source(bundles: bundles)}),
        _refused(message),
        reason: '$bundles',
      );
    }
    // Two repositories may each hold a bundle at the same path.
    expect(
      _parse({'one': _source(), 'two': _source()}).knowledgeSources,
      hasLength(2),
    );
  });
}
